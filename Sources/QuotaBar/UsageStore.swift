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
            restartTimer()
            if oldValue.claudeSource != settings.claudeSource {
                refreshNow()
            }
        }
    }
    @Published var isRefreshing: Bool = false
    @Published var lastRefreshDate: Date?
    @Published var launchAtLogin: Bool = false
    @Published var historyVersion: Int = 0

    let history = HistoryStore()
    private let notifications = NotificationManager()
    private let claudeProvider = ClaudeProvider()
    private let antigravityProvider = AntigravityProvider()
    private let codexProvider = CodexProvider()
    private var refreshTimer: Timer?
    private var activeTask: Task<Void, Never>?

    private static var cacheURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("QuotaBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("last_snapshots.json")
    }

    private var wakeObserver: NSObjectProtocol?

    init() {
        self.settings = AppSettings.load()
        self.launchAtLogin = Self.readLaunchAtLoginState()
        self.snapshots = Self.loadCachedSnapshots()
        if settings.notificationsEnabled {
            notifications.requestAuthorizationIfNeeded()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.refreshNow()
            }
        }
        restartTimer()
        refreshNow()
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    /// Recommends which enabled, healthy provider currently has the most usable headroom.
    /// Uses the true bottleneck (`min(5h headroom, weekly headroom)`) so a 100%-weekly provider is never recommended.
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

    /// Soonest upcoming reset across all enabled providers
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

    /// Multi-line tooltip for hovering over the macOS menu bar item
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

    func refreshNow() {
        activeTask?.cancel()
        let enabled = settings.enabledProviders
        let claudePref = settings.claudeSource
        isRefreshing = true

        activeTask = Task { [claudeProvider, antigravityProvider, codexProvider] in
            var results: [ProviderID: ProviderSnapshot] = [:]

            await withTaskGroup(of: (ProviderID, ProviderSnapshot).self) { group in
                if enabled.contains(.claude) {
                    group.addTask { (.claude, await claudeProvider.fetch(sourcePreference: claudePref)) }
                }
                if enabled.contains(.antigravity) {
                    group.addTask { (.antigravity, await antigravityProvider.fetch()) }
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
                    self.snapshots[id] = fresh
                    self.history.record(snapshot: fresh)
                    self.notifications.evaluate(snapshot: fresh, enabled: self.settings.notificationsEnabled)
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
            refreshNow()
        }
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

        refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(settings.refreshIntervalSeconds), repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNow()
            }
        }
    }
}
