import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
final class UsageStore: ObservableObject {
    @Published var snapshots: [ProviderID: ProviderSnapshot] = [:]
    @Published var settings: AppSettings {
        didSet {
            settings.save()
            if settings.notificationsEnabled {
                notifications.requestAuthorizationIfNeeded()
            }
            if oldValue.refreshIntervalSeconds != settings.refreshIntervalSeconds {
                restartTimer()
            }
            if oldValue.claudeSource != settings.claudeSource {
                refreshNow(forceAll: true)
            }
        }
    }
    @Published var isRefreshing: Bool = false
    @Published var lastRefreshDate: Date?
    @Published var launchAtLogin: Bool = false
    @Published var historyVersion: Int = 0
    @Published var activeProvider: ProviderID?
    @Published var selectedTab: PopoverTab = .overview
    @Published var snapshotTriggerCount: Int = 0

    let history = HistoryStore()
    private let notifications = NotificationManager()
    private let claudeProvider = ClaudeProvider()
    private let antigravityProvider = AntigravityProvider()
    private let codexProvider = CodexProvider()
    private var refreshTimer: Timer?
    private var activeTask: Task<Void, Never>?
    private var isDisplayAsleep: Bool = false
    private var lastHeavyAntigravityPoll: Date = .distantPast
    private var sessionWatcher: SessionWatcher?
    private var lastWatcherRefresh: Date = .distantPast
    private var activeProviderEnteredAt: Date?
    private var lastBurstAutoRefresh: Date = .distantPast

    private static var cacheURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("QuotaBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("last_snapshots.json")
    }

    private var wakeObserver: NSObjectProtocol?
    private var screenSleepObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var appActivateObserver: NSObjectProtocol?

    init() {
        self.settings = AppSettings.load()
        self.launchAtLogin = Self.readLaunchAtLoginState()
        self.snapshots = Self.loadCachedSnapshots()
        self.activeProvider = Self.detectProvider(for: NSWorkspace.shared.frontmostApplication)
        if self.activeProvider != nil {
            self.activeProviderEnteredAt = Date()
        }
        if settings.notificationsEnabled {
            notifications.requestAuthorizationIfNeeded()
        }

        let nc = NSWorkspace.shared.notificationCenter
        screenSleepObserver = nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isDisplayAsleep = true }
        }
        screenWakeObserver = nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.refreshNow(forceAll: true)
            }
        }
        wakeObserver = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplayAsleep = false
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                self?.refreshNow(forceAll: true)
            }
        }
        appActivateObserver = nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in
                self?.handleFrontmostAppChange(app)
            }
        }

        sessionWatcher = SessionWatcher { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isDisplayAsleep else { return }
                let now = Date()
                guard now.timeIntervalSince(self.lastWatcherRefresh) >= 12.0 else { return }
                self.lastWatcherRefresh = now
                self.refreshNow(forceAll: true)
            }
        }

        restartTimer()
        refreshNow(forceAll: true)
    }

    deinit {
        sessionWatcher?.stop()
        let nc = NSWorkspace.shared.notificationCenter
        if let wakeObserver { nc.removeObserver(wakeObserver) }
        if let screenSleepObserver { nc.removeObserver(screenSleepObserver) }
        if let screenWakeObserver { nc.removeObserver(screenWakeObserver) }
        if let appActivateObserver { nc.removeObserver(appActivateObserver) }
    }

    private func handleFrontmostAppChange(_ app: NSRunningApplication?) {
        let now = Date()
        let previous = activeProvider
        let current = Self.detectProvider(for: app)

        // If the user just left an AI app after spending >=20s in it, quietly refresh so burst usage shows up right away
        if let prev = previous, prev != current,
           let entered = activeProviderEnteredAt,
           now.timeIntervalSince(entered) >= 20.0,
           now.timeIntervalSince(lastBurstAutoRefresh) >= 45.0,
           !isDisplayAsleep {
            lastBurstAutoRefresh = now
            refreshNow(forceAll: false)
        }

        activeProvider = current
        activeProviderEnteredAt = current != nil ? now : nil
    }

    private static func detectProvider(for app: NSRunningApplication?) -> ProviderID? {
        guard let app else { return nil }
        let bid = (app.bundleIdentifier ?? "").lowercased()
        let name = (app.localizedName ?? "").lowercased()
        if bid.contains("anthropic") || bid.contains("claude") || name == "claude" || name.hasPrefix("claude ") {
            return .claude
        }
        if bid.contains("antigravity") || name.contains("antigravity") {
            return .antigravity
        }
        if bid.contains("openai") || bid.contains("codex") || name == "codex" || name == "chatgpt" {
            return .codex
        }
        return nil
    }

    func openMacApp(for provider: ProviderID) {
        let appNames: [String]
        switch provider {
        case .claude: appNames = ["Claude"]
        case .antigravity: appNames = ["Antigravity", "Antigravity IDE"]
        case .codex: appNames = ["Codex", "ChatGPT"]
        }
        Task {
            for name in appNames {
                let res = await ShellRunner.run(executablePath: "/usr/bin/open", arguments: ["-a", name], timeout: 4.0)
                if res.exitCode == 0 { return }
            }
            if let url = provider.usageWebURL {
                _ = await MainActor.run { NSWorkspace.shared.open(url) }
            }
        }
    }

    var bestProviderNow: ProviderID? {
        let now = Date()
        let candidates = ProviderID.allCases
            .filter { settings.enabledProviders.contains($0) }
            .compactMap { id -> (ProviderID, Double)? in
                guard let snap = snapshots[id], snap.status == .ok,
                      let bottleneck = snap.bottleneckPercent(now: now) else { return nil }
                let usableHeadroom = max(0, 100 - bottleneck)
                guard usableHeadroom >= 10 else { return nil }
                return (id, usableHeadroom)
            }
        guard !candidates.isEmpty else { return nil }
        return candidates.max(by: { $0.1 < $1.1 })?.0
    }

    var nextResetSummary: (provider: ProviderID, label: String, date: Date)? {
        let now = Date()
        var best: (ProviderID, String, Date)?
        for id in ProviderID.allCases where settings.enabledProviders.contains(id) {
            guard let snap = snapshots[id], snap.status == .ok else { continue }
            for win in snap.allWindows {
                guard let reset = win.resetsAt, reset > now else { continue }
                if best == nil || reset < best!.2 {
                    best = (id, win.label, reset)
                }
            }
        }
        return best
    }

    var menuBarTooltip: String {
        let now = Date()
        var lines: [String] = ["QuotaBar — Click or press ⌘⇧U"]
        for id in ProviderID.allCases where settings.enabledProviders.contains(id) {
            if let snap = snapshots[id], snap.status == .ok {
                let p = snap.primaryWindow.map { "5h \(Int($0.effectiveUsedPercent(now: now).rounded()))%" }
                let s = snap.secondaryWindow.map { "7d \(Int($0.effectiveUsedPercent(now: now).rounded()))%" }
                let joined = [p, s].compactMap { $0 }.joined(separator: " · ")
                lines.append("\(id.displayName): \(joined.isEmpty ? "OK" : joined)")
            } else {
                lines.append("\(id.displayName): Offline")
            }
        }
        return lines.joined(separator: "\n")
    }

    func paceForecast(for provider: ProviderID, window: QuotaWindow) -> PaceForecast? {
        history.forecastPace(for: provider, window: window)
    }

    func recentSamples(for provider: ProviderID, hours: Double) -> [UsageSample] {
        _ = historyVersion
        return history.recentSamples(for: provider, hours: hours)
    }

    var claudeAccounts: [ClaudeAccountRecord] {
        _ = historyVersion
        return history.claudeAccounts
    }

    func accounts(for provider: ProviderID) -> [ClaudeAccountRecord] {
        _ = historyVersion
        return history.accounts(for: provider)
    }

    func refreshNow(forceAll: Bool = true) {
        if !forceAll && isDisplayAsleep { return }
        activeTask?.cancel()
        let enabled = settings.enabledProviders
        let claudePref = settings.claudeSource

        // Throttle heavy `agy` CLI subprocess spawning in background polls to at most every 5 min
        let now = Date()
        let shouldPollAntigravity = enabled.contains(.antigravity) && (
            forceAll ||
            snapshots[.antigravity] == nil ||
            now.timeIntervalSince(lastHeavyAntigravityPoll) >= 300.0
        )
        if shouldPollAntigravity {
            lastHeavyAntigravityPoll = now
        }

        isRefreshing = true

        activeTask = Task { [claudeProvider, antigravityProvider, codexProvider] in
            var results: [ProviderID: ProviderSnapshot] = [:]

            await withTaskGroup(of: (ProviderID, ProviderSnapshot).self) { group in
                if enabled.contains(.claude) {
                    group.addTask { (.claude, await claudeProvider.fetch(sourcePreference: claudePref)) }
                }
                if shouldPollAntigravity {
                    group.addTask { (.antigravity, await antigravityProvider.fetch(sourcePreference: claudePref)) }
                }
                if enabled.contains(.codex) {
                    group.addTask { (.codex, await codexProvider.fetch()) }
                }

                for await (id, snap) in group {
                    results[id] = snap
                }
            }

            guard !Task.isCancelled else { return }

            for (id, fresh) in results {
                if fresh.status == .ok {
                    // If a CLI source (like `agy -p /usage`) omits the email, carry forward the active account
                    // so the card header stays populated and HistoryStore updates this account instead of duplicating it.
                    let resolved: ProviderSnapshot
                    if fresh.cleanedAccountLabel == nil,
                       let fallbackEmail = self.snapshots[id]?.cleanedAccountLabel ?? self.history.accounts(for: id).first?.email {
                        resolved = ProviderSnapshot(
                            provider: fresh.provider,
                            status: fresh.status,
                            sourceName: fresh.sourceName,
                            accountLabel: fallbackEmail,
                            planLabel: fresh.planLabel,
                            primaryWindow: fresh.primaryWindow,
                            secondaryWindow: fresh.secondaryWindow,
                            extraWindows: fresh.extraWindows,
                            statusMessage: fresh.statusMessage,
                            diagnosticTrace: fresh.diagnosticTrace,
                            updatedAt: fresh.updatedAt,
                            isCachedStale: fresh.isCachedStale
                        )
                    } else {
                        resolved = fresh
                    }
                    self.snapshots[id] = resolved
                    self.history.record(snapshot: resolved)
                    self.notifications.evaluate(snapshot: resolved, enabled: self.settings.notificationsEnabled)
                } else if let previous = self.snapshots[id], previous.status == .ok,
                          (fresh.status == .degraded || fresh.status == .needsAuth) {
                    self.snapshots[id] = previous.markedStale(
                        withReason: fresh.statusMessage ?? "Showing last known usage.",
                        trace: fresh.diagnosticTrace
                    )
                } else {
                    self.snapshots[id] = fresh
                }
            }

            for id in ProviderID.allCases where !enabled.contains(id) {
                self.snapshots.removeValue(forKey: id)
            }

            self.saveCachedSnapshots()
            self.historyVersion += 1
            self.lastRefreshDate = Date()
            self.isRefreshing = false
        }
    }

    func toggleProvider(_ id: ProviderID) {
        if settings.enabledProviders.contains(id) {
            if settings.enabledProviders.count > 1 {
                settings.enabledProviders.remove(id)
                snapshots.removeValue(forKey: id)
            }
        } else {
            settings.enabledProviders.insert(id)
            if !settings.providerOrder.contains(id) {
                settings.providerOrder.append(id)
            }
            refreshNow(forceAll: true)
        }
    }

    func moveProvider(_ id: ProviderID, offset: Int) {
        var order = settings.providerOrder
        for p in ProviderID.allCases where !order.contains(p) {
            order.append(p)
        }
        guard let idx = order.firstIndex(of: id) else { return }
        let target = idx + offset
        guard target >= 0 && target < order.count else { return }
        order.swapAt(idx, target)
        settings.providerOrder = order
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard #available(macOS 13.0, *) else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = Self.readLaunchAtLoginState()
        } catch {
            launchAtLogin = Self.readLaunchAtLoginState()
        }
    }

    private static func readLaunchAtLoginState() -> Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    func copySummaryToClipboard() {
        var lines: [String] = ["QuotaBar Usage Summary"]
        let now = Date()
        for id in ProviderID.allCases where settings.enabledProviders.contains(id) {
            guard let snap = snapshots[id] else {
                lines.append("- \(id.displayName): Loading...")
                continue
            }
            if snap.status == .ok {
                let parts = snap.allWindows.map { win -> String in
                    let pct = settings.showRemainingInsteadOfUsed
                        ? "\(Int(win.remainingPercent(now: now).rounded()))% left"
                        : "\(Int(win.effectiveUsedPercent(now: now).rounded()))% used"
                    let reset = win.formattedResetCountdown(now: now).map { " (\($0))" } ?? ""
                    return "\(win.label): \(pct)\(reset)"
                }
                let stale = snap.isCachedStale ? " [cached]" : ""
                lines.append("- \(id.displayName) [\(snap.sourceName)]\(stale): \(parts.joined(separator: " | "))")
            } else {
                lines.append("- \(id.displayName): \(snap.statusMessage ?? snap.status.rawValue)")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    func copyDiagnosticsToClipboard() {
        var lines: [String] = ["QuotaBar Diagnostics (\(ISO8601DateFormatter().string(from: Date())))"]
        for id in ProviderID.allCases {
            lines.append("\n[\(id.displayName)]")
            if let snap = snapshots[id] {
                lines.append("status=\(snap.status.rawValue) source=\(snap.sourceName) stale=\(snap.isCachedStale)")
                if let msg = snap.statusMessage {
                    lines.append("message=\(msg)")
                }
                for step in snap.diagnosticTrace {
                    lines.append("  - \(step)")
                }
            } else {
                lines.append("no snapshot yet")
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    private func saveCachedSnapshots() {
        let validOnly = snapshots.filter { $0.value.status == .ok }
        guard !validOnly.isEmpty, let data = try? JSONEncoder().encode(validOnly) else { return }
        try? data.write(to: Self.cacheURL, options: .atomic)
    }

    private static func loadCachedSnapshots() -> [ProviderID: ProviderSnapshot] {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([ProviderID: ProviderSnapshot].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func restartTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard settings.refreshIntervalSeconds > 0 else { return }

        let interval = TimeInterval(settings.refreshIntervalSeconds)
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNow(forceAll: false)
            }
        }
        // Coalesce timer wakeups so macOS App Nap & efficiency cores can sleep
        t.tolerance = max(10.0, interval * 0.25)
        refreshTimer = t
    }
}
