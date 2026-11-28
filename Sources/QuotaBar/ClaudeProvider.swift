import Foundation

struct ClaudeProvider: Sendable {
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    func fetch(sourcePreference: ClaudeSourcePreference = .auto) async -> ProviderSnapshot {
        var trace: [String] = []
        let accountEmail = readLocalAccountEmail()

        if sourcePreference == .auto || sourcePreference == .desktopOnly {
            if let desktopSession = await DesktopStoreReader.readClaudeDesktopSession(trace: &trace) {
                if let snap = await fetchViaDesktopSession(session: desktopSession, fallbackEmail: accountEmail, trace: &trace) {
                    return snap
                }
            }
            if sourcePreference == .desktopOnly {
                return ProviderSnapshot(
                    provider: .claude,
                    status: .needsAuth,
                    sourceName: "Claude Desktop",
                    accountLabel: accountEmail,
                    statusMessage: "Sign in to Claude Desktop (or switch Claude source to Auto/CLI in Settings).",
                    diagnosticTrace: trace
                )
            }
        }

        let tokenCandidates = await resolveOAuthTokenCandidates(trace: &trace)

        var lastHTTPCode: Int?
        var lastSource = "Claude Code"

        for candidate in tokenCandidates {
            lastSource = candidate.source
            do {
                let (data, httpCode) = try await fetchOAuthUsage(token: candidate.token)
                lastHTTPCode = httpCode
                trace.append("\(candidate.source): HTTP \(httpCode)")

                if httpCode == 200 {
                    if let parsed = Self.parseUsagePayload(
                        data: data,
                        accountEmail: accountEmail,
                        sourceName: candidate.source,
                        trace: trace
                    ) {
                        return parsed
                    }
                    let preview = String(data: data.prefix(160), encoding: .utf8) ?? "<binary>"
                    trace.append("Unrecognized payload: \(preview)")
                } else if httpCode == 429 {
                    return ProviderSnapshot(
                        provider: .claude,
                        status: .degraded,
                        sourceName: candidate.source,
                        accountLabel: accountEmail,
                        statusMessage: "Anthropic usage endpoint rate-limited (429). Retrying automatically.",
                        diagnosticTrace: trace
                    )
                }
            } catch {
                trace.append("\(candidate.source): \(error.localizedDescription)")
            }
        }

        if let code = lastHTTPCode, code == 401 || code == 403 {
            return ProviderSnapshot(
                provider: .claude,
                status: .needsAuth,
                sourceName: lastSource,
                accountLabel: accountEmail,
                statusMessage: "Claude OAuth token expired (HTTP \(code)). Run `claude` in Terminal to refresh.",
                diagnosticTrace: trace
            )
        }

        if ShellRunner.findExecutable(named: "claude") != nil || accountEmail != nil {
            return ProviderSnapshot(
                provider: .claude,
                status: .needsAuth,
                sourceName: "Claude Code",
                accountLabel: accountEmail,
                statusMessage: "Sign in via `claude` (`/login`) and click Always Allow on Keychain prompt.",
                diagnosticTrace: trace
            )
        }

        return ProviderSnapshot(
            provider: .claude,
            status: .notInstalled,
            sourceName: "Claude",
            statusMessage: "Install Claude Desktop or Claude Code CLI to track usage.",
            diagnosticTrace: trace
        )
    }

    private func fetchViaDesktopSession(
        session: DesktopStoreReader.ClaudeDesktopSession,
        fallbackEmail: String?,
        trace: inout [String]
    ) async -> ProviderSnapshot? {
        guard let result = await DesktopStoreReader.fetchClaudeDesktopUsage(
            session: session,
            fallbackEmail: fallbackEmail,
            trace: &trace
        ) else {
            return nil
        }
        return Self.parseUsagePayload(
            data: result.data,
            accountEmail: result.email,
            planLabel: result.planLabel,
            sourceName: "Claude Desktop",
            trace: trace
        )
    }

    private func resolveOAuthTokenCandidates(trace: inout [String]) async -> [(token: String, source: String)] {
        var candidates: [(token: String, source: String)] = []
        var seen = Set<String>()

        func add(_ token: String?, source: String) {
            guard let t = token?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return }
            if seen.insert(t).inserted {
                candidates.append((t, source))
            }
        }

        // 1. Environment variable override
        if let envToken = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"], !envToken.isEmpty {
            add(envToken, source: "Env OAuth")
            trace.append("Found CLAUDE_CODE_OAUTH_TOKEN")
        }

        // 2. macOS Login Keychain ("Claude Code-credentials")
        let keychainResult = await ShellRunner.run(
            executablePath: "/usr/bin/security",
            arguments: ["find-generic-password", "-s", "Claude Code-credentials", "-w"],
            timeout: 5.0
        )
        if keychainResult.exitCode == 0 {
            let decoded = DateParsing.decodePossibleHexUTF8(keychainResult.stdout)
            if let token = Self.extractAccessToken(fromCredentialsString: decoded) {
                add(token, source: "OAuth (Keychain)")
                trace.append("Keychain `Claude Code-credentials`: token found")
            } else {
                trace.append("Keychain `Claude Code-credentials`: entry had no claudeAiOauth.accessToken")
            }
        } else {
            let err = keychainResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            trace.append("Keychain `Claude Code-credentials`: exit \(keychainResult.exitCode) \(err.prefix(80))")
        }

        // 3. Credentials file ($CLAUDE_CONFIG_DIR/.credentials.json & ~/.claude/.credentials.json)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var filePaths: [String] = []
        if let customDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !customDir.isEmpty {
            filePaths.append("\(customDir)/.credentials.json")
        }
        filePaths.append("\(home)/.claude/.credentials.json")

        for path in filePaths {
            if let data = FileManager.default.contents(atPath: path),
               let raw = String(data: data, encoding: .utf8) {
                if let token = Self.extractAccessToken(fromCredentialsString: raw) {
                    add(token, source: "OAuth (Credentials File)")
                    trace.append("Credentials file \(path): token found")
                } else {
                    trace.append("Credentials file \(path): no claudeAiOauth.accessToken")
                }
            }
        }

        return candidates
    }

    static func extractAccessToken(fromCredentialsString raw: String) -> String? {
        let decoded = DateParsing.decodePossibleHexUTF8(raw)
        guard !decoded.isEmpty else { return nil }
        guard let data = decoded.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return decoded.hasPrefix("sk-ant-") ? decoded : nil
        }

        if let oauth = json["claudeAiOauth"] as? [String: Any],
           let token = (oauth["accessToken"] as? String) ?? (oauth["access_token"] as? String),
           !token.isEmpty {
            return token
        }
        if let token = (json["accessToken"] as? String) ?? (json["access_token"] as? String),
           !token.isEmpty {
            return token
        }
        return nil
    }

    private func readLocalAccountEmail() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = "\(home)/.claude.json"
        guard let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let oauthAccount = json["oauthAccount"] as? [String: Any],
           let email = oauthAccount["emailAddress"] as? String, !email.isEmpty {
            return email
        }
        return nil
    }

    private func fetchOAuthUsage(token: String) async throws -> (Data, Int) {
        var request = URLRequest(url: Self.usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-code/2.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (data, code)
    }

    static func parseUsagePayload(
        data: Data,
        accountEmail: String?,
        planLabel: String = "Claude",
        sourceName: String,
        trace: [String] = []
    ) -> ProviderSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Format A (newer 2026 schema): structured `limits` array
        if let limitsArray = json["limits"] as? [[String: Any]], !limitsArray.isEmpty {
            var parsedWindows: [QuotaWindow] = []
            for item in limitsArray {
                guard let percent = extractPercent(from: item) else { continue }
                let rawName = (item["name"] as? String)
                    ?? (item["label"] as? String)
                    ?? (item["type"] as? String)
                    ?? (item["window"] as? String)
                    ?? "Limit"
                let label = humanizeLimitLabel(rawName)
                let resetDate = DateParsing.parseFlexibleDate(item["resets_at"] ?? item["resetsAt"] ?? item["reset_at"])
                parsedWindows.append(QuotaWindow(label: label, usedPercent: percent, resetsAt: resetDate))
            }
            if !parsedWindows.isEmpty {
                let primary = parsedWindows.first
                let secondary = parsedWindows.count > 1 ? parsedWindows[1] : nil
                let extras = parsedWindows.count > 2 ? Array(parsedWindows.dropFirst(2)) : []
                return ProviderSnapshot(
                    provider: .claude,
                    status: .ok,
                    sourceName: sourceName,
                    accountLabel: accountEmail,
                    planLabel: "Claude",
                    primaryWindow: primary,
                    secondaryWindow: secondary,
                    extraWindows: extras,
                    diagnosticTrace: trace
                )
            }
        }

        // Format B (classic flat keys): five_hour / seven_day / seven_day_opus / seven_day_sonnet
        let primary = parseBucket(json["five_hour"] as? [String: Any], label: "5-Hour Session")
        let secondary = parseBucket(json["seven_day"] as? [String: Any], label: "Weekly (All Models)")

        var extras: [QuotaWindow] = []
        if let opus = parseBucket(json["seven_day_opus"] as? [String: Any], label: "Weekly (Opus)") {
            extras.append(opus)
        }
        if let sonnet = parseBucket(json["seven_day_sonnet"] as? [String: Any], label: "Weekly (Sonnet)") {
            extras.append(sonnet)
        }
        if let extraUsage = json["extra_usage"] as? [String: Any],
           let isEnabled = extraUsage["is_enabled"] as? Bool, isEnabled,
           let utilization = extractPercent(from: extraUsage) {
            let usedCredits = (extraUsage["used_credits"] as? Double).map { String(format: "$%.2f", $0 / 100.0) }
            let limitCredits = (extraUsage["monthly_limit"] as? Double).map { String(format: "$%.2f", $0 / 100.0) }
            let detail = (usedCredits != nil && limitCredits != nil) ? "\(usedCredits!) / \(limitCredits!)" : nil
            extras.append(QuotaWindow(label: "Extra Usage", usedPercent: utilization, detail: detail))
        }

        guard primary != nil || secondary != nil || !extras.isEmpty else {
            return nil
        }

        return ProviderSnapshot(
            provider: .claude,
            status: .ok,
            sourceName: sourceName,
            accountLabel: accountEmail,
            planLabel: "Claude",
            primaryWindow: primary,
            secondaryWindow: secondary,
            extraWindows: extras,
            diagnosticTrace: trace
        )
    }

    private static func humanizeLimitLabel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("five_hour") || lower.contains("5_hour") || lower == "session" {
            return "5-Hour Session"
        }
        if lower == "seven_day" || lower == "weekly" {
            return "Weekly (All Models)"
        }
        if lower.contains("opus") { return "Weekly (Opus)" }
        if lower.contains("sonnet") { return "Weekly (Sonnet)" }
        return raw.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func parseBucket(_ dict: [String: Any]?, label: String) -> QuotaWindow? {
        guard let dict, let percent = extractPercent(from: dict) else { return nil }
        let resetDate = DateParsing.parseFlexibleDate(dict["resets_at"] ?? dict["resetsAt"])
        return QuotaWindow(label: label, usedPercent: percent, resetsAt: resetDate)
    }

    private static func extractPercent(from dict: [String: Any]) -> Double? {
        for key in ["utilization", "used_percent", "usedPercent", "percent_used", "percentUsed"] {
            if let value = dict[key] as? Double {
                // Anthropic returns `utilization` on a 0...100 scale (so 1.0 == 1%, not 100%).
                // Only convert strictly fractional ratios (0 < value < 1.0).
                return (value > 0 && value < 1.0 && key == "utilization") ? value * 100.0 : value
            }
            if let intVal = dict[key] as? Int {
                return Double(intVal)
            }
        }
        return nil
    }
}
