import Foundation
import SwiftUI

enum ProviderID: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude
    case antigravity
    case codex

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        }
    }

    var shortCode: String {
        switch self {
        case .claude: return "CL"
        case .antigravity: return "AG"
        case .codex: return "CX"
        }
    }

    var singleLetter: String {
        switch self {
        case .claude: return "C"
        case .antigravity: return "A"
        case .codex: return "X"
        }
    }

    var accentColor: Color {
        switch self {
        case .claude: return Color(red: 0.87, green: 0.46, blue: 0.32)
        case .antigravity: return Color(red: 0.28, green: 0.56, blue: 0.99)
        case .codex: return Color(red: 0.14, green: 0.76, blue: 0.56)
        }
    }

    var accentGradient: LinearGradient {
        switch self {
        case .claude:
            return LinearGradient(
                colors: [Color(red: 0.94, green: 0.56, blue: 0.38), Color(red: 0.80, green: 0.38, blue: 0.26)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .antigravity:
            return LinearGradient(
                colors: [Color(red: 0.34, green: 0.62, blue: 1.0), Color(red: 0.44, green: 0.38, blue: 0.96)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .codex:
            return LinearGradient(
                colors: [Color(red: 0.18, green: 0.82, blue: 0.62), Color(red: 0.08, green: 0.62, blue: 0.50)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    var usageWebURL: URL? {
        switch self {
        case .claude: return URL(string: "https://claude.ai")
        case .antigravity: return URL(string: "https://antigravity.google")
        case .codex: return URL(string: "https://chatgpt.com")
        }
    }

    var cliLoginCommand: String {
        switch self {
        case .claude: return "claude"
        case .antigravity: return "agy"
        case .codex: return "codex"
        }
    }
}

struct QuotaWindow: Codable, Equatable, Identifiable, Sendable {
    var id: String { label }
    let label: String
    /// Percentage used in range 0...100
    let usedPercent: Double
    let resetsAt: Date?
    let detail: String?

    init(label: String, usedPercent: Double, resetsAt: Date? = nil, detail: String? = nil) {
        self.label = label
        self.usedPercent = min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.detail = detail
    }

    func effectiveUsedPercent(now: Date = Date()) -> Double {
        if let resetsAt, resetsAt <= now {
            return 0
        }
        return usedPercent
    }

    func remainingPercent(now: Date = Date()) -> Double {
        max(0, 100 - effectiveUsedPercent(now: now))
    }

    /// Consistent visual fill fraction:
    /// - Remaining mode (fuel/battery): 100% left -> 1.0 (full), 0% left -> 0.0 (empty)
    /// - Used mode: 0% used -> 0.0 (empty), 100% used -> 1.0 (full)
    func fillFraction(showRemaining: Bool, now: Date = Date()) -> Double {
        let value = showRemaining ? remainingPercent(now: now) : effectiveUsedPercent(now: now)
        return min(max(value / 100.0, 0), 1)
    }

    func displayPercent(showRemaining: Bool, now: Date = Date()) -> Double {
        showRemaining ? remainingPercent(now: now) : effectiveUsedPercent(now: now)
    }

    func statusLevel(now: Date = Date()) -> UsageLevel {
        let pct = effectiveUsedPercent(now: now)
        if pct >= 90 { return .critical }
        if pct >= 75 { return .warning }
        return .normal
    }

    /// Expected visual position (0...1) along the progress bar based on time elapsed in the window.
    func paceMarkerFraction(showRemaining: Bool, now: Date = Date()) -> Double? {
        guard let resetsAt else { return nil }
        let remainingSec = resetsAt.timeIntervalSince(now)
        guard remainingSec > 60 else { return nil }
        let lower = label.lowercased()
        let totalDuration: TimeInterval
        if lower.contains("5-hour") || lower.contains("five") || remainingSec <= 5.5 * 3600 {
            totalDuration = 5.0 * 3600.0
        } else if lower.contains("week") || lower.contains("7") || remainingSec <= 7.5 * 86_400 {
            totalDuration = 7.0 * 86_400.0
        } else {
            return nil
        }
        let timeLeftFrac = min(max(remainingSec / totalDuration, 0.02), 0.98)
        return showRemaining ? timeLeftFrac : (1.0 - timeLeftFrac)
    }

    func formattedResetCountdown(now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let interval = resetsAt.timeIntervalSince(now)
        if interval <= 0 {
            return effectiveUsedPercent(now: now) > 0 ? "soon" : nil
        }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            let df = DateFormatter()
            df.dateFormat = "MMM d"
            return "\(days)d \(hours)h · \(df.string(from: resetsAt))"
        } else if hours > 0 {
            let tf = DateFormatter()
            tf.timeStyle = .short
            tf.dateStyle = .none
            return "\(hours)h \(minutes)m · \(tf.string(from: resetsAt))"
        } else {
            let tf = DateFormatter()
            tf.timeStyle = .short
            tf.dateStyle = .none
            return "\(max(1, minutes))m · \(tf.string(from: resetsAt))"
        }
    }

    /// Ultra-compact countdown for the menu bar (e.g. "42m", "1h29m", "5d").
    func shortMenuBarCountdown(now: Date = Date()) -> String? {
        guard let resetsAt else { return nil }
        let interval = resetsAt.timeIntervalSince(now)
        if interval <= 0 {
            return effectiveUsedPercent(now: now) > 0 ? "soon" : nil
        }
        let totalMinutes = Int(interval / 60)
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return "\(days)d"
        } else if hours > 0 {
            return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
        } else {
            return "\(max(1, minutes))m"
        }
    }
}

enum UsageLevel: String, Codable, Sendable {
    case normal
    case warning
    case critical

    var color: Color {
        switch self {
        case .normal: return Color(red: 0.20, green: 0.80, blue: 0.50)
        case .warning: return Color(red: 0.98, green: 0.64, blue: 0.18)
        case .critical: return Color(red: 0.96, green: 0.32, blue: 0.34)
        }
    }

    var barGradient: LinearGradient {
        switch self {
        case .normal:
            return LinearGradient(
                colors: [Color(red: 0.24, green: 0.84, blue: 0.56), Color(red: 0.14, green: 0.72, blue: 0.46)],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .warning:
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.72, blue: 0.24), Color(red: 0.95, green: 0.52, blue: 0.14)],
                startPoint: .leading,
                endPoint: .trailing
            )
        case .critical:
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.40, blue: 0.36), Color(red: 0.90, green: 0.22, blue: 0.28)],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}

enum ProviderStatus: String, Codable, Sendable {
    case ok
    case degraded
    case needsAuth
    case notInstalled
    case error
}

struct ProviderSnapshot: Codable, Equatable, Sendable {
    let provider: ProviderID
    let status: ProviderStatus
    let sourceName: String
    let accountLabel: String?
    let planLabel: String?
    let primaryWindow: QuotaWindow?
    let secondaryWindow: QuotaWindow?
    let extraWindows: [QuotaWindow]
    let statusMessage: String?
    let diagnosticTrace: [String]
    let updatedAt: Date
    let isCachedStale: Bool

    init(
        provider: ProviderID,
        status: ProviderStatus,
        sourceName: String,
        accountLabel: String? = nil,
        planLabel: String? = nil,
        primaryWindow: QuotaWindow? = nil,
        secondaryWindow: QuotaWindow? = nil,
        extraWindows: [QuotaWindow] = [],
        statusMessage: String? = nil,
        diagnosticTrace: [String] = [],
        updatedAt: Date = Date(),
        isCachedStale: Bool = false
    ) {
        self.provider = provider
        self.status = status
        self.sourceName = sourceName
        self.accountLabel = accountLabel
        self.planLabel = planLabel
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.extraWindows = extraWindows
        self.statusMessage = statusMessage
        self.diagnosticTrace = diagnosticTrace
        self.updatedAt = updatedAt
        self.isCachedStale = isCachedStale
    }

    func headlinePercent(now: Date = Date()) -> Double? {
        primaryWindow?.effectiveUsedPercent(now: now) ?? secondaryWindow?.effectiveUsedPercent(now: now)
    }

    /// True limiting percentage across both 5-hour and weekly windows.
    func bottleneckPercent(now: Date = Date()) -> Double? {
        let p = primaryWindow?.effectiveUsedPercent(now: now)
        let s = secondaryWindow?.effectiveUsedPercent(now: now)
        switch (p, s) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    /// Selects the consistent window percent & countdown according to the user's MenuBarWindowPreference,
    /// while automatically overriding to the hard-locked window whenever either 5-Hour or Weekly hits 0% left
    /// so the menu bar never shows a misleading green 100% when the provider is unusable.
    func menuBarMetric(for pref: MenuBarWindowPreference, now: Date = Date()) -> (used: Double?, countdown: String?) {
        let pUsed = primaryWindow?.effectiveUsedPercent(now: now)
        let sUsed = secondaryWindow?.effectiveUsedPercent(now: now)

        // Hard-lockout automatic override: if either window is at 0% left (99.5%+ used), surface that lockout
        if let s = sUsed, s >= 99.5 {
            if let p = pUsed, p >= 99.5 {
                // Both maxed: show whichever unlocks later (the true bottleneck)
                if let pReset = primaryWindow?.resetsAt, let sReset = secondaryWindow?.resetsAt, pReset > sReset {
                    return (p, primaryWindow?.shortMenuBarCountdown(now: now))
                }
            }
            return (s, secondaryWindow?.shortMenuBarCountdown(now: now))
        }
        if let p = pUsed, p >= 99.5 {
            return (p, primaryWindow?.shortMenuBarCountdown(now: now))
        }

        switch pref {
        case .fiveHour:
            if let p = primaryWindow {
                return (p.effectiveUsedPercent(now: now), p.shortMenuBarCountdown(now: now))
            }
            if let s = secondaryWindow {
                return (s.effectiveUsedPercent(now: now), s.shortMenuBarCountdown(now: now))
            }
            return (nil, nil)
        case .weekly:
            if let s = secondaryWindow {
                return (s.effectiveUsedPercent(now: now), s.shortMenuBarCountdown(now: now))
            }
            if let p = primaryWindow {
                return (p.effectiveUsedPercent(now: now), p.shortMenuBarCountdown(now: now))
            }
            return (nil, nil)
        case .bottleneck:
            switch (pUsed, sUsed) {
            case let (a?, b?):
                if b > a {
                    return (b, secondaryWindow?.shortMenuBarCountdown(now: now))
                }
                return (a, primaryWindow?.shortMenuBarCountdown(now: now))
            case let (a?, nil):
                return (a, primaryWindow?.shortMenuBarCountdown(now: now))
            case let (nil, b?):
                return (b, secondaryWindow?.shortMenuBarCountdown(now: now))
            case (nil, nil):
                return (nil, nil)
            }
        }
    }

    /// Compact reset countdown for the limiting window (or soonest active reset).
    func limitingResetCountdown(now: Date = Date()) -> String? {
        menuBarMetric(for: .bottleneck, now: now).countdown
    }

    var cleanedPlanLabel: String? {
        guard let raw = planLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower == provider.displayName.lowercased() || lower == "google \(provider.displayName.lowercased())" {
            return nil
        }
        return raw
    }

    var cleanedAccountLabel: String? {
        guard var raw = accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasSuffix("'s Organization") {
            raw = String(raw.dropLast("'s Organization".count))
        }
        return raw
    }

    var allWindows: [QuotaWindow] {
        var result: [QuotaWindow] = []
        if let primaryWindow { result.append(primaryWindow) }
        if let secondaryWindow { result.append(secondaryWindow) }
        result.append(contentsOf: extraWindows)
        return result
    }

    func markedStale(withReason reason: String, trace: [String]) -> ProviderSnapshot {
        ProviderSnapshot(
            provider: provider,
            status: .ok,
            sourceName: sourceName,
            accountLabel: accountLabel,
            planLabel: planLabel,
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            extraWindows: extraWindows,
            statusMessage: reason,
            diagnosticTrace: trace,
            updatedAt: updatedAt,
            isCachedStale: true
        )
    }
}

enum MenuBarDisplayMode: String, CaseIterable, Identifiable, Codable {
    case swissNative = "swiss_native"
    case statsStacked = "stats_stacked"
    case batteryCapsules = "battery_capsules"
    case dualBars = "dual_bars"
    case highestOnly = "highest_only"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .swissNative: return "Swiss Monochrome (Icon + %)"
        case .statsStacked: return "Stats Stacked (Compact)"
        case .batteryCapsules: return "Battery Capsules"
        case .dualBars: return "Dual Bars (5h / 7d)"
        case .highestOnly: return "Most Used Only"
        }
    }
}

enum PopoverTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case trends = "Trends"
    case settings = "Settings"

    var id: String { rawValue }

    var next: PopoverTab {
        switch self {
        case .overview: return .trends
        case .trends: return .settings
        case .settings: return .overview
        }
    }
}

enum MenuBarWindowPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case fiveHour = "five_hour"
    case weekly = "weekly"
    case bottleneck = "bottleneck"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fiveHour: return "5-Hour Session"
        case .weekly: return "Weekly Limit"
        case .bottleneck: return "Auto (Lowest)"
        }
    }

    var shortBadge: String {
        switch self {
        case .fiveHour: return "5h"
        case .weekly: return "7d"
        case .bottleneck: return "Auto"
        }
    }

    var next: MenuBarWindowPreference {
        switch self {
        case .fiveHour: return .weekly
        case .weekly: return .bottleneck
        case .bottleneck: return .fiveHour
        }
    }
}

enum ClaudeSourcePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case desktopOnly = "desktop"
    case cliOnly = "cli"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto (Desktop first)"
        case .desktopOnly: return "Desktop App Only"
        case .cliOnly: return "CLI Only"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var enabledProviders: Set<ProviderID> = Set(ProviderID.allCases)
    var providerOrder: [ProviderID] = ProviderID.allCases
    var refreshIntervalSeconds: Int = 180
    var displayMode: MenuBarDisplayMode = .swissNative
    var menuBarWindow: MenuBarWindowPreference = .fiveHour
    var showRemainingInsteadOfUsed: Bool = true
    var showResetCountdownInMenuBar: Bool = true
    var privacyMode: Bool = false
    var notificationsEnabled: Bool = true
    var compactCards: Bool = false
    var claudeSource: ClaudeSourcePreference = .auto

    var orderedEnabledProviders: [ProviderID] {
        let base = providerOrder.filter { enabledProviders.contains($0) }
        let missing = ProviderID.allCases.filter { enabledProviders.contains($0) && !base.contains($0) }
        return base + missing
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabledProviders = try c.decodeIfPresent(Set<ProviderID>.self, forKey: .enabledProviders) ?? Set(ProviderID.allCases)
        providerOrder = try c.decodeIfPresent([ProviderID].self, forKey: .providerOrder) ?? ProviderID.allCases
        refreshIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? 180
        displayMode = try c.decodeIfPresent(MenuBarDisplayMode.self, forKey: .displayMode) ?? .swissNative
        menuBarWindow = try c.decodeIfPresent(MenuBarWindowPreference.self, forKey: .menuBarWindow) ?? .fiveHour
        showRemainingInsteadOfUsed = try c.decodeIfPresent(Bool.self, forKey: .showRemainingInsteadOfUsed) ?? true
        showResetCountdownInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showResetCountdownInMenuBar) ?? true
        privacyMode = try c.decodeIfPresent(Bool.self, forKey: .privacyMode) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        compactCards = try c.decodeIfPresent(Bool.self, forKey: .compactCards) ?? false
        claudeSource = try c.decodeIfPresent(ClaudeSourcePreference.self, forKey: .claudeSource) ?? .auto
    }

    static let storageKey = "QuotaBar.AppSettings.v4"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

enum DateParsing {
    static func parseFlexibleDate(_ value: Any?) -> Date? {
        if let number = value as? Double {
            return number > 1_000_000_000_000 ? Date(timeIntervalSince1970: number / 1000.0) : Date(timeIntervalSince1970: number)
        }
        if let intVal = value as? Int {
            let d = Double(intVal)
            return d > 1_000_000_000_000 ? Date(timeIntervalSince1970: d / 1000.0) : Date(timeIntervalSince1970: d)
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numeric = Double(trimmed) {
                return parseFlexibleDate(numeric)
            }
            let isoFractional = ISO8601DateFormatter()
            isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = isoFractional.date(from: trimmed) {
                return date
            }
            let isoBasic = ISO8601DateFormatter()
            isoBasic.formatOptions = [.withInternetDateTime]
            if let date = isoBasic.date(from: trimmed) {
                return date
            }
        }
        return nil
    }

    static func decodePossibleHexUTF8(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.count % 2 == 0 else { return trimmed }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        guard trimmed.unicodeScalars.allSatisfy({ hexChars.contains($0) }) else { return trimmed }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(trimmed.count / 2)
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex {
            let next = trimmed.index(idx, offsetBy: 2)
            guard let byte = UInt8(trimmed[idx..<next], radix: 16) else { return trimmed }
            bytes.append(byte)
            idx = next
        }
        if let decoded = String(bytes: bytes, encoding: .utf8), !decoded.isEmpty {
            return decoded
        }
        return trimmed
    }
}
