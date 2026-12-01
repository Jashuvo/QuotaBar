import Foundation

struct UsageSample: Codable, Equatable, Identifiable, Sendable {
    var id: TimeInterval { timestamp.timeIntervalSince1970 }
    let timestamp: Date
    let primaryUsed: Double
    let secondaryUsed: Double?
}

struct ClaudeAccountRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String { email }
    let email: String
    let planLabel: String?
    let fiveHourUsed: Double?
    let fiveHourResetsAt: Date?
    let weeklyUsed: Double?
    let weeklyResetsAt: Date?
    let lastSeenAt: Date

    var normalizedEmail: String {
        var raw = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasSuffix("'s Organization") {
            raw = String(raw.dropLast("'s Organization".count))
        }
        return raw.lowercased()
    }

    /// Returns the last observed 5h used %, or nil if its window has already passed since lastSeenAt (never fabricates 100% left).
    func effectiveFiveHourUsed(now: Date = Date()) -> Double? {
        guard let used = fiveHourUsed else { return nil }
        if let reset = fiveHourResetsAt, reset <= now { return nil }
        return used
    }

    /// Returns the last observed weekly used %, or nil if its window has already passed since lastSeenAt (never fabricates 100% left).
    func effectiveWeeklyUsed(now: Date = Date()) -> Double? {
        guard let used = weeklyUsed else { return nil }
        if let reset = weeklyResetsAt, reset <= now { return nil }
        return used
    }
}

struct PaceForecast: Equatable, Sendable {
    enum Severity: Sendable {
        case chill
        case steady
        case fast
        case maxed
    }

    let label: String
    let severity: Severity
}

final class HistoryStore {
    private static let maxAgeSeconds: TimeInterval = 7 * 24 * 3600
    private static let maxSamplesPerProvider = 1500

    private(set) var samples: [ProviderID: [UsageSample]] = [:]
    private(set) var claudeAccounts: [ClaudeAccountRecord] = []
    private(set) var accountsByProvider: [ProviderID: [ClaudeAccountRecord]] = [:]

    private static var appSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("QuotaBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var historyURL: URL { appSupportDir.appendingPathComponent("history.json") }
    private static var accountsURL: URL { appSupportDir.appendingPathComponent("claude_accounts.json") }
    private static var allAccountsURL: URL { appSupportDir.appendingPathComponent("provider_accounts.json") }

    init() {
        load()
    }

    func record(snapshot: ProviderSnapshot) {
        guard snapshot.status == .ok, !snapshot.isCachedStale else { return }
        let now = Date()

        if let primary = snapshot.headlinePercent(now: now) {
            let secondary = snapshot.secondaryWindow?.effectiveUsedPercent(now: now)
            var list = samples[snapshot.provider] ?? []

            // Avoid duplicate samples within 45s unless value changed noticeably
            if let last = list.last,
               now.timeIntervalSince(last.timestamp) < 45,
               abs(last.primaryUsed - primary) < 0.5 {
                // Skip redundant write
            } else {
                list.append(UsageSample(timestamp: now, primaryUsed: primary, secondaryUsed: secondary))
                let cutoff = now.addingTimeInterval(-Self.maxAgeSeconds)
                list = list.filter { $0.timestamp >= cutoff }
                if list.count > Self.maxSamplesPerProvider {
                    list = Array(list.suffix(Self.maxSamplesPerProvider))
                }
                samples[snapshot.provider] = list
                saveHistory()
            }
        }

        if let email = snapshot.cleanedAccountLabel, !email.isEmpty {
            let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let record = ClaudeAccountRecord(
                email: email,
                planLabel: snapshot.planLabel,
                fiveHourUsed: snapshot.primaryWindow?.usedPercent,
                fiveHourResetsAt: snapshot.primaryWindow?.resetsAt,
                weeklyUsed: snapshot.secondaryWindow?.usedPercent,
                weeklyResetsAt: snapshot.secondaryWindow?.resetsAt,
                lastSeenAt: now
            )
            var list = accountsByProvider[snapshot.provider] ?? []
            list.removeAll { $0.normalizedEmail == normalized }
            list.insert(record, at: 0)
            if list.count > 8 { list = Array(list.prefix(8)) }
            accountsByProvider[snapshot.provider] = list
            if snapshot.provider == .claude {
                claudeAccounts = list
            }
            saveAccounts()
        }
    }

    func recentSamples(for provider: ProviderID, hours: Double) -> [UsageSample] {
        let cutoff = Date().addingTimeInterval(-hours * 3600)
        return (samples[provider] ?? []).filter { $0.timestamp >= cutoff }
    }

    func forecastPace(for provider: ProviderID, window: QuotaWindow, now: Date = Date()) -> PaceForecast? {
        let currentUsed = window.effectiveUsedPercent(now: now)
        if currentUsed >= 99.5 {
            return PaceForecast(label: "Limit reached", severity: .maxed)
        }
        guard let resetsAt = window.resetsAt else { return nil }
        let remainingSec = resetsAt.timeIntervalSince(now)
        guard remainingSec > 60 else { return nil }

        // Estimate burn rate from samples in the last 90 minutes (only positive progression)
        let recent = recentSamples(for: provider, hours: 1.5)
        if recent.count >= 2, let first = recent.first, let last = recent.last {
            let dtHours = last.timestamp.timeIntervalSince(first.timestamp) / 3600.0
            let delta = last.primaryUsed - first.primaryUsed
            if dtHours >= 0.05, delta > 1.5 {
                let ratePerHour = delta / dtHours
                let hoursToFull = (100.0 - currentUsed) / ratePerHour
                let remainingHours = remainingSec / 3600.0
                if hoursToFull < remainingHours * 0.92 {
                    let minsToFull = max(5, Int(hoursToFull * 60))
                    if minsToFull >= 60 {
                        return PaceForecast(label: "Hits 100% in ~\(minsToFull / 60)h \(minsToFull % 60)m", severity: .fast)
                    } else {
                        return PaceForecast(label: "Hits 100% in ~\(minsToFull)m", severity: .fast)
                    }
                }
            }
        }

        // Fallback: compare current usage vs elapsed fraction of 5-hour window
        let isWeekly = window.label.lowercased().contains("week")
        let totalDuration: TimeInterval = isWeekly ? 7 * 24 * 3600 : 5 * 3600
        let elapsedFraction = max(0.05, min(1.0, (totalDuration - remainingSec) / totalDuration))
        let expectedEvenPercent = elapsedFraction * 100.0

        if currentUsed > expectedEvenPercent + 18 {
            return PaceForecast(label: "Ahead of even pace", severity: .steady)
        }
        return PaceForecast(label: "On track", severity: .chill)
    }

    private func load() {
        if let data = try? Data(contentsOf: Self.historyURL),
           let decoded = try? JSONDecoder().decode([ProviderID: [UsageSample]].self, from: data) {
            self.samples = decoded
        }
        if let data = try? Data(contentsOf: Self.allAccountsURL),
           let decoded = try? JSONDecoder().decode([ProviderID: [ClaudeAccountRecord]].self, from: data) {
            self.accountsByProvider = decoded
            self.claudeAccounts = decoded[.claude] ?? []
        } else if let data = try? Data(contentsOf: Self.accountsURL),
                  let decoded = try? JSONDecoder().decode([ClaudeAccountRecord].self, from: data) {
            self.claudeAccounts = decoded
            self.accountsByProvider[.claude] = decoded
        }
    }

    func accounts(for provider: ProviderID) -> [ClaudeAccountRecord] {
        accountsByProvider[provider] ?? []
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(samples) {
            try? data.write(to: Self.historyURL, options: .atomic)
        }
    }

    private func saveAccounts() {
        if let data = try? JSONEncoder().encode(accountsByProvider) {
            try? data.write(to: Self.allAccountsURL, options: .atomic)
        }
        if let data = try? JSONEncoder().encode(claudeAccounts) {
            try? data.write(to: Self.accountsURL, options: .atomic)
        }
    }
}
