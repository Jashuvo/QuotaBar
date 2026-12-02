import AppKit
import Foundation

private final class LocalhostTrustDelegate: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           (host == "127.0.0.1" || host == "localhost" || host == "::1") {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

struct AntigravityProvider: Sendable {
    private struct LanguageServerCandidate {
        let pid: Int
        let csrfToken: String?
        let explicitPort: Int?
        let kind: String
    }

    func fetch(sourcePreference: ClaudeSourcePreference = .auto) async -> ProviderSnapshot {
        var trace: [String] = []
        var desktopIdentity: (email: String?, plan: String?) = (nil, nil)
        var fallbackDesktopSnap: ProviderSnapshot?

        // 1. Environment variable override
        if let envAddr = ProcessInfo.processInfo.environment["ANTIGRAVITY_LS_ADDRESS"], !envAddr.isEmpty {
            let envCsrf = ProcessInfo.processInfo.environment["ANTIGRAVITY_CSRF_TOKEN"]
            trace.append("Probing ANTIGRAVITY_LS_ADDRESS=\(envAddr)")
            if let snap = await probeAddress(envAddr, csrfToken: envCsrf, sourceName: "Antigravity LS", trace: &trace) {
                if hasDistinctFiveHourAndWeekly(snap) { return snap }
                desktopIdentity = (snap.cleanedAccountLabel ?? desktopIdentity.email, snap.cleanedPlanLabel ?? desktopIdentity.plan)
                fallbackDesktopSnap = fallbackDesktopSnap ?? snap
            }
        }

        // 2. Desktop App / IDE language server + state.vscdb (unless CLI Only is chosen)
        if sourcePreference == .auto || sourcePreference == .desktopOnly {
            let candidates = await discoverLanguageServers(trace: &trace)
            for candidate in candidates {
                var ports = await listeningPorts(forPID: candidate.pid)
                if let explicit = candidate.explicitPort, !ports.contains(explicit) {
                    ports.insert(explicit, at: 0)
                }
                trace.append("\(candidate.kind) (pid \(candidate.pid)): ports \(ports)")
                for port in ports {
                    if let snap = await probeLanguageServer(port: port, csrfToken: candidate.csrfToken, sourceName: candidate.kind, trace: &trace) {
                        // Always capture the live active Desktop email/plan from GetUserStatus
                        if desktopIdentity.email == nil, let e = snap.cleanedAccountLabel {
                            desktopIdentity.email = e
                        }
                        if desktopIdentity.plan == nil, let p = snap.cleanedPlanLabel {
                            desktopIdentity.plan = p
                        }
                        // If this endpoint gave us true separate 5-Hour + Weekly windows, use it right away.
                        // Otherwise (GetUserStatus only reports per-model bottleneck), keep looking for CloudCode / agy CLI!
                        if hasDistinctFiveHourAndWeekly(snap) {
                            return applyingIdentity(desktopIdentity, to: snap)
                        }
                        if fallbackDesktopSnap == nil {
                            fallbackDesktopSnap = snap
                        }
                        break
                    }
                }
            }

            if let stateToken = DesktopStoreReader.readAntigravityStateDBToken(trace: &trace) {
                if let apiSnap = await fetchCloudCodeQuota(token: stateToken, sourceName: "Antigravity Desktop", trace: &trace) {
                    if hasDistinctFiveHourAndWeekly(apiSnap) {
                        return applyingIdentity(desktopIdentity, to: apiSnap)
                    }
                    if fallbackDesktopSnap == nil { fallbackDesktopSnap = apiSnap }
                }
            }
        }

        // 3. Official Antigravity CLI (`agy -p /usage --output-format json`) — returns true 5-Hour + Weekly buckets
        if sourcePreference == .auto || sourcePreference == .cliOnly {
            if let agyPath = ShellRunner.findExecutable(named: "agy", envOverrideKey: "AGY_PATH") {
                trace.append("Found agy CLI at \(agyPath)")
                if let cliSnap = await fetchViaAgyCLI(agyPath: agyPath, preferredEmail: desktopIdentity.email, trace: &trace) {
                    return applyingIdentity(desktopIdentity, to: cliSnap)
                }
            }
        }

        // 4. macOS Keychain (`service: gemini, account: antigravity`) -> Cloud Code quota summary
        if let token = await readAgyKeychainToken(trace: &trace) {
            if let apiSnap = await fetchCloudCodeQuota(token: token, sourceName: "Antigravity Keychain", trace: &trace) {
                return applyingIdentity(desktopIdentity, to: apiSnap)
            }
        }

        // 5. If we got a single-window Desktop snapshot earlier and couldn't upgrade it, return it cleanly
        if let fallbackDesktopSnap {
            return applyingIdentity(desktopIdentity, to: fallbackDesktopSnap)
        }

        let hasAgyCLI = ShellRunner.findExecutable(named: "agy", envOverrideKey: "AGY_PATH") != nil
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let hasAntigravityApp = FileManager.default.fileExists(atPath: "/Applications/Antigravity.app")
            || FileManager.default.fileExists(atPath: "/Applications/Antigravity IDE.app")
            || FileManager.default.fileExists(atPath: "\(home)/Library/Application Support/Antigravity")
            || FileManager.default.fileExists(atPath: "\(home)/.gemini/antigravity")

        if hasAgyCLI || hasAntigravityApp {
            return ProviderSnapshot(
                provider: .antigravity,
                status: .degraded,
                sourceName: hasAntigravityApp ? "Antigravity App" : "agy CLI",
                statusMessage: "Open Antigravity Desktop or sign in via `agy` so QuotaBar can read your live quota.",
                diagnosticTrace: trace
            )
        }

        return ProviderSnapshot(
            provider: .antigravity,
            status: .notInstalled,
            sourceName: "Antigravity",
            statusMessage: "Antigravity app or `agy` CLI not detected on this Mac.",
            diagnosticTrace: trace
        )
    }

    private func isAntigravityAppRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let name = (app.localizedName ?? "").lowercased()
            let bundle = (app.bundleIdentifier ?? "").lowercased()
            return name.contains("antigravity") || bundle.contains("antigravity")
        }
    }

    private func discoverLanguageServers(trace: inout [String]) async -> [LanguageServerCandidate] {
        let ps = await ShellRunner.run(
            executablePath: "/bin/ps",
            arguments: ["-ax", "-o", "pid=,command="],
            timeout: 4.0
        )
        guard ps.exitCode == 0 else {
            trace.append("ps failed (exit \(ps.exitCode))")
            return []
        }

        var appMatches: [LanguageServerCandidate] = []
        var cliMatches: [LanguageServerCandidate] = []
        var ideMatches: [LanguageServerCandidate] = []

        for rawLine in ps.stdout.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let firstSpace = line.firstIndex(where: { $0.isWhitespace }) else { continue }
            guard let pid = Int(line[..<firstSpace]) else { continue }
            let cmd = String(line[firstSpace...]).trimmingCharacters(in: .whitespaces)
            let lower = cmd.lowercased()

            let isLangServer = lower.contains("language_server") || lower.contains("language-server")
            let isAgyHub = (lower.contains("/agy ") || lower.hasPrefix("agy ")) && lower.contains("--hub")
            let isAntigravity = lower.contains("antigravity") || lower.contains("/agy") || isAgyHub

            guard (isLangServer || isAgyHub) && isAntigravity else { continue }

            let csrf = extractFlag("--csrf_token", from: cmd)
            let explicitPort = extractFlag("--hub-port", from: cmd).flatMap(Int.init)
                ?? extractFlag("--extension_server_port", from: cmd).flatMap(Int.init)

            if lower.contains("antigravity-ide") || lower.contains("antigravity ide.app") {
                ideMatches.append(LanguageServerCandidate(pid: pid, csrfToken: csrf, explicitPort: explicitPort, kind: "Antigravity IDE"))
            } else if isAgyHub || lower.contains("antigravity-cli") || lower.contains("antigravity_cli") {
                cliMatches.append(LanguageServerCandidate(pid: pid, csrfToken: csrf, explicitPort: explicitPort, kind: "agy Hub"))
            } else {
                appMatches.append(LanguageServerCandidate(pid: pid, csrfToken: csrf, explicitPort: explicitPort, kind: "Antigravity App"))
            }
        }

        let all = appMatches + cliMatches + ideMatches
        if all.isEmpty {
            trace.append("No running Antigravity language_server process found")
        }
        return all
    }

    private func extractFlag(_ flag: String, from command: String) -> String? {
        let parts = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for idx in 0..<parts.count {
            if parts[idx] == flag, idx + 1 < parts.count {
                return parts[idx + 1]
            }
            if parts[idx].hasPrefix("\(flag)=") {
                return String(parts[idx].dropFirst(flag.count + 1))
            }
        }
        return nil
    }

    private func listeningPorts(forPID pid: Int) async -> [Int] {
        let lsof = await ShellRunner.run(
            executablePath: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-p", "\(pid)", "-iTCP", "-sTCP:LISTEN"],
            timeout: 4.0
        )
        guard lsof.exitCode == 0 else { return [] }

        var ports: [Int] = []
        let regex = try? NSRegularExpression(pattern: #":(\d+)\s+\(LISTEN\)"#)
        for line in lsof.stdout.split(separator: "\n") {
            let str = String(line)
            let range = NSRange(str.startIndex..<str.endIndex, in: str)
            if let match = regex?.firstMatch(in: str, range: range),
               let portRange = Range(match.range(at: 1), in: str),
               let port = Int(str[portRange]),
               !ports.contains(port) {
                ports.append(port)
            }
        }
        return ports
    }

    private func probeLanguageServer(
        port: Int,
        csrfToken: String?,
        sourceName: String,
        trace: inout [String]
    ) async -> ProviderSnapshot? {
        for host in ["127.0.0.1", "[::1]"] {
            if let snap = await probeAddress("\(host):\(port)", csrfToken: csrfToken, sourceName: sourceName, trace: &trace) {
                return snap
            }
        }
        return nil
    }

    private func probeAddress(
        _ hostPort: String,
        csrfToken: String?,
        sourceName: String,
        trace: inout [String]
    ) async -> ProviderSnapshot? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 3.5
        let delegate = LocalhostTrustDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let endpoints = [
            "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary",
            "/exa.language_server_pb.LanguageServerService/GetUserStatus",
            "/exa.language_server_pb.LanguageServerService/GetCommandModelConfigs"
        ]

        let cleaned = hostPort
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        for scheme in ["https", "http"] {
            for endpoint in endpoints {
                guard let url = URL(string: "\(scheme)://\(cleaned)\(endpoint)") else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
                if let csrfToken, !csrfToken.isEmpty {
                    request.setValue(csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
                }
                request.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)

                do {
                    let (data, response) = try await session.data(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                    guard code == 200 else { continue }
                    if let parsed = Self.parseAntigravityPayload(data: data, sourceName: sourceName, trace: trace) {
                        return parsed
                    }
                } catch {
                    continue
                }
            }
        }
        return nil
    }

    private func hasDistinctFiveHourAndWeekly(_ snap: ProviderSnapshot) -> Bool {
        guard let p = snap.primaryWindow, let s = snap.secondaryWindow else { return false }
        let pLower = p.label.lowercased()
        let sLower = s.label.lowercased()
        let pIsShort = pLower.contains("5-hour") || pLower.contains("five") || (p.resetsAt.map { $0.timeIntervalSinceNow <= 6.5 * 3600 } ?? false)
        let sIsLong = sLower.contains("week") || (s.resetsAt.map { $0.timeIntervalSinceNow > 6.5 * 3600 } ?? false)
        return pIsShort && sIsLong
    }

    private func applyingIdentity(_ identity: (email: String?, plan: String?), to snap: ProviderSnapshot) -> ProviderSnapshot {
        let resolvedEmail = identity.email ?? snap.cleanedAccountLabel
        let resolvedPlan = snap.cleanedPlanLabel ?? identity.plan ?? snap.planLabel
        if resolvedEmail == snap.accountLabel && resolvedPlan == snap.planLabel {
            return snap
        }
        return ProviderSnapshot(
            provider: snap.provider,
            status: snap.status,
            sourceName: snap.sourceName,
            accountLabel: resolvedEmail,
            planLabel: resolvedPlan,
            primaryWindow: snap.primaryWindow,
            secondaryWindow: snap.secondaryWindow,
            extraWindows: snap.extraWindows,
            statusMessage: snap.statusMessage,
            diagnosticTrace: snap.diagnosticTrace,
            updatedAt: snap.updatedAt,
            isCachedStale: snap.isCachedStale
        )
    }

    private func fetchViaAgyCLI(agyPath: String, preferredEmail: String? = nil, trace: inout [String]) async -> ProviderSnapshot? {
        var env = ShellRunner.enrichedEnvironment
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        let res = await ShellRunner.run(
            executablePath: agyPath,
            arguments: ["-p", "/usage", "--output-format", "json"],
            timeout: 12.0,
            environment: env
        )
        trace.append("agy -p /usage: exit \(res.exitCode), len \(res.stdout.count)")
        guard res.exitCode == 0, !res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let trimmed = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsed: ProviderSnapshot?
        if let data = trimmed.data(using: .utf8) {
            parsed = Self.parseAntigravityPayload(data: data, sourceName: "agy CLI", trace: trace)
        }
        if parsed == nil, let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            let slice = String(trimmed[start...end])
            if let data = slice.data(using: .utf8) {
                parsed = Self.parseAntigravityPayload(data: data, sourceName: "agy CLI", trace: trace)
            }
        }
        if let snap = parsed {
            if preferredEmail != nil || snap.cleanedAccountLabel != nil {
                return snap
            }
            if let cliEmail = await resolveAgyEmail(agyPath: agyPath, env: env) {
                return ProviderSnapshot(
                    provider: snap.provider,
                    status: snap.status,
                    sourceName: snap.sourceName,
                    accountLabel: cliEmail,
                    planLabel: snap.planLabel,
                    primaryWindow: snap.primaryWindow,
                    secondaryWindow: snap.secondaryWindow,
                    extraWindows: snap.extraWindows,
                    statusMessage: snap.statusMessage,
                    diagnosticTrace: snap.diagnosticTrace,
                    updatedAt: snap.updatedAt,
                    isCachedStale: snap.isCachedStale
                )
            }
            return snap
        }
        let preview = String(trimmed.prefix(160)).replacingOccurrences(of: "\n", with: " ")
        trace.append("agy JSON unrecognized: \(preview)")
        return nil
    }

    private func resolveAgyEmail(agyPath: String, env: [String: String]) async -> String? {
        let emailPattern = #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
        guard let regex = try? NSRegularExpression(pattern: emailPattern) else { return nil }

        func findEmail(in text: String) -> String? {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                guard let r = Range(match.range, in: text) else { continue }
                let email = String(text[r])
                let lower = email.lowercased()
                if !lower.hasSuffix(".gserviceaccount.com") && !lower.hasPrefix("noreply@") {
                    return email
                }
            }
            return nil
        }

        // 1. Try `agy auth status` (fast local check)
        for args in [["auth", "status"], ["whoami"]] {
            let res = await ShellRunner.run(executablePath: agyPath, arguments: args, timeout: 3.0, environment: env)
            let combined = res.stdout + "\n" + res.stderr
            if let email = findEmail(in: combined) {
                return email
            }
        }

        // 2. Check Keychain `gemini` / `antigravity` entry for email or JWT id_token email claim
        for args in [
            ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"],
            ["find-generic-password", "-s", "antigravity-cli", "-w"],
            ["find-generic-password", "-s", "agy", "-w"]
        ] {
            let res = await ShellRunner.run(executablePath: "/usr/bin/security", arguments: args, timeout: 2.5)
            guard res.exitCode == 0 else { continue }
            let decoded = DateParsing.decodePossibleHexUTF8(res.stdout)
            if let email = findEmail(in: decoded) { return email }
            if let data = decoded.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let idToken = (json["id_token"] as? String) ?? ((json["token"] as? [String: Any])?["id_token"] as? String) {
                let parts = idToken.split(separator: ".")
                if parts.count >= 2 {
                    var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                    while b64.count % 4 != 0 { b64.append("=") }
                    if let payload = Data(base64Encoded: b64),
                       let str = String(data: payload, encoding: .utf8),
                       let email = findEmail(in: str) {
                        return email
                    }
                }
            }
        }
        return nil
    }

    private func readAgyKeychainToken(trace: inout [String]) async -> String? {
        let queries: [[String]] = [
            ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"],
            ["find-generic-password", "-s", "antigravity-cli", "-w"],
            ["find-generic-password", "-s", "agy", "-w"],
            ["find-generic-password", "-s", "Google Antigravity", "-w"]
        ]

        for args in queries {
            let res = await ShellRunner.run(
                executablePath: "/usr/bin/security",
                arguments: args,
                timeout: 3.5
            )
            guard res.exitCode == 0 else { continue }
            let decoded = DateParsing.decodePossibleHexUTF8(res.stdout)
            guard !decoded.isEmpty else { continue }

            if let data = decoded.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let nested = (json["token"] as? [String: Any]) ?? (json["oauth"] as? [String: Any]) ?? json
                if let token = (nested["access_token"] as? String) ?? (nested["accessToken"] as? String), !token.isEmpty {
                    trace.append("Keychain \(args[2]): OAuth token found")
                    return token
                }
            } else if decoded.hasPrefix("ya29.") {
                trace.append("Keychain \(args[2]): Google OAuth token found")
                return decoded
            }
        }

        trace.append("No Antigravity OAuth token found in Keychain")
        return nil
    }

    private func fetchCloudCodeQuota(token: String, sourceName: String, trace: inout [String]) async -> ProviderSnapshot? {
        let urls = [
            "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
            "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota"
        ]
        for urlString in urls {
            guard let url = URL(string: urlString) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 8
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("{}".utf8)

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                trace.append("CloudCode \(url.lastPathComponent): HTTP \(code)")
                guard code == 200 else { continue }
                if let snap = Self.parseAntigravityPayload(data: data, sourceName: sourceName, trace: trace) {
                    return snap
                }
            } catch {
                trace.append("CloudCode error: \(error.localizedDescription)")
            }
        }
        return nil
    }

    static func parseAntigravityPayload(
        data: Data,
        sourceName: String,
        trace: [String] = []
    ) -> ProviderSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Unwrap CLI envelopes: {"command":{"data":{...}}}, {"data":{...}}, {"result":{...}}, {"usage":{...}}
        var root = json
        if let command = root["command"] as? [String: Any] {
            if let cmdData = command["data"] as? [String: Any] {
                root = cmdData
            } else {
                root = command
            }
        } else if let nestedData = root["data"] as? [String: Any] {
            root = nestedData
        } else if let result = root["result"] as? [String: Any] {
            root = result
        } else if let usage = root["usage"] as? [String: Any] {
            root = usage
        }

        if let summary = parseQuotaSummaryShape(root, envelope: json, sourceName: sourceName, trace: trace) {
            return summary
        }

        if let userStatus = parseGetUserStatusShape(root, sourceName: sourceName, trace: trace) {
            return userStatus
        }

        return nil
    }

    private static func parseQuotaSummaryShape(
        _ json: [String: Any],
        envelope: [String: Any],
        sourceName: String,
        trace: [String]
    ) -> ProviderSnapshot? {
        var flatBuckets: [(groupLabel: String, bucket: [String: Any])] = []

        // Shape 1: groups[].buckets[] (agy -p /usage --output-format json & RetrieveUserQuotaSummary)
        let groupArrays: [[[String: Any]]] = [
            (json["groups"] as? [[String: Any]]) ?? [],
            (json["quotaGroups"] as? [[String: Any]]) ?? [],
            (json["quota_groups"] as? [[String: Any]]) ?? [],
            (json["modelGroups"] as? [[String: Any]]) ?? [],
            (json["model_groups"] as? [[String: Any]]) ?? []
        ]

        for groups in groupArrays where !groups.isEmpty {
            for group in groups {
                let gLabel = (group["label"] as? String)
                    ?? (group["displayName"] as? String)
                    ?? (group["display_name"] as? String)
                    ?? (group["name"] as? String)
                    ?? (group["modelGroup"] as? String)
                    ?? (group["model_group"] as? String)
                    ?? "Models"

                if let nestedBuckets = (group["buckets"] as? [[String: Any]])
                    ?? (group["windows"] as? [[String: Any]])
                    ?? (group["quotas"] as? [[String: Any]]),
                   !nestedBuckets.isEmpty {
                    for b in nestedBuckets {
                        flatBuckets.append((gLabel, b))
                    }
                } else {
                    flatBuckets.append((gLabel, group))
                }
            }
            if !flatBuckets.isEmpty { break }
        }

        // Shape 2: top-level flat buckets[] / quotas[]
        if flatBuckets.isEmpty {
            let directBuckets = (json["buckets"] as? [[String: Any]])
                ?? (json["quotas"] as? [[String: Any]])
                ?? []
            for b in directBuckets {
                let gLabel = (b["modelGroup"] as? String)
                    ?? (b["model_group"] as? String)
                    ?? (b["modelId"] as? String)
                    ?? (b["label"] as? String)
                    ?? (b["name"] as? String)
                    ?? "Models"
                flatBuckets.append((gLabel, b))
            }
        }

        guard !flatBuckets.isEmpty else { return nil }

        var fiveHourWindows: [QuotaWindow] = []
        var weeklyWindows: [QuotaWindow] = []

        for (groupLabel, bucket) in flatBuckets {
            let remainingFraction = doubleValue(bucket["remainingFraction"] ?? bucket["remaining_fraction"])
            let remainingPercent = doubleValue(bucket["remainingPercent"] ?? bucket["remaining_percent"] ?? bucket["percent_remaining"])
            let usedPercent: Double?
            if let rem = remainingFraction {
                let normalized = rem > 1.0 ? rem / 100.0 : rem
                usedPercent = (1.0 - min(max(normalized, 0), 1)) * 100.0
            } else if let remPct = remainingPercent {
                usedPercent = max(0, 100.0 - remPct)
            } else if let used = doubleValue(bucket["usedPercent"] ?? bucket["used_percent"] ?? bucket["utilization"]) {
                usedPercent = used <= 1.0 && used > 0 ? used * 100.0 : used
            } else {
                usedPercent = nil
            }

            guard let pct = usedPercent else { continue }
            let resetDate = DateParsing.parseFlexibleDate(
                bucket["resetTime"] ?? bucket["reset_time"] ?? bucket["resetsAt"] ?? bucket["resets_at"]
            )
            let windowType = (
                (bucket["windowType"] as? String)
                ?? (bucket["window_type"] as? String)
                ?? (bucket["window"] as? String)
                ?? (bucket["period"] as? String)
                ?? ""
            ).lowercased()

            let cleanGroup = groupLabel.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespaces)

            let resetIsLong = resetDate.map { $0.timeIntervalSinceNow > 6.5 * 3600 } ?? false
            let isWeekly = windowType.contains("week") || windowType.contains("7d") || windowType.contains("7_day") || windowType.contains("168") || (windowType.isEmpty && resetIsLong)
            if isWeekly {
                weeklyWindows.append(QuotaWindow(label: "Weekly (\(cleanGroup))", usedPercent: pct, resetsAt: resetDate))
            } else {
                fiveHourWindows.append(QuotaWindow(label: "5-Hour (\(cleanGroup))", usedPercent: pct, resetsAt: resetDate))
            }
        }

        // Prefer Antigravity's primary Gemini model group for the headline 5-Hour & Weekly gauges
        // so a maxed secondary group (like Claude/GPT) never makes Gemini look 0% / Limit reached.
        let geminiFiveHour = fiveHourWindows.filter { $0.label.lowercased().contains("gemini") }
        let geminiWeekly = weeklyWindows.filter { $0.label.lowercased().contains("gemini") }

        let primary = geminiFiveHour.max(by: { $0.usedPercent < $1.usedPercent })
            ?? fiveHourWindows.max(by: { $0.usedPercent < $1.usedPercent })
        let secondary = geminiWeekly.max(by: { $0.usedPercent < $1.usedPercent })
            ?? weeklyWindows.max(by: { $0.usedPercent < $1.usedPercent })
        let extras = (fiveHourWindows + weeklyWindows).filter { $0 != primary && $0 != secondary }

        guard primary != nil || secondary != nil else { return nil }

        let email = (json["email"] as? String)
            ?? (json["userEmail"] as? String)
            ?? (json["account"] as? String)
            ?? (envelope["email"] as? String)
        let plan = (json["planName"] as? String)
            ?? (json["plan_name"] as? String)
            ?? (json["tier"] as? String)
            ?? (json["plan"] as? String)
            ?? "Antigravity"

        let resolvedEmail = email ?? DesktopStoreReader.readAntigravityStateDBEmail()

        return ProviderSnapshot(
            provider: .antigravity,
            status: .ok,
            sourceName: sourceName,
            accountLabel: resolvedEmail,
            planLabel: plan,
            primaryWindow: primary,
            secondaryWindow: secondary,
            extraWindows: extras,
            diagnosticTrace: trace
        )
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private static func parseGetUserStatusShape(
        _ json: [String: Any],
        sourceName: String,
        trace: [String]
    ) -> ProviderSnapshot? {
        let userStatus = (json["userStatus"] as? [String: Any]) ?? json
        let email = userStatus["email"] as? String
        let planStatus = userStatus["planStatus"] as? [String: Any]
        let planInfo = planStatus?["planInfo"] as? [String: Any]
        let planName = (planInfo?["planName"] as? String) ?? (planInfo?["teamsTier"] as? String)

        let cascade = userStatus["cascadeModelConfigData"] as? [String: Any]
        let configs = (cascade?["clientModelConfigs"] as? [[String: Any]])
            ?? (json["clientModelConfigs"] as? [[String: Any]])
            ?? []

        var shortWindows: [QuotaWindow] = []
        var longWindows: [QuotaWindow] = []
        for cfg in configs {
            guard let quotaInfo = cfg["quotaInfo"] as? [String: Any] else { continue }
            guard let remaining = quotaInfo["remainingFraction"] as? Double else { continue }
            let label = (cfg["label"] as? String) ?? "Model"
            let usedPercent = (1.0 - min(max(remaining, 0), 1)) * 100.0
            let resetDate = DateParsing.parseFlexibleDate(quotaInfo["resetTime"])
            let isLong = resetDate.map { $0.timeIntervalSinceNow > 6.5 * 3600 } ?? false
            if isLong {
                longWindows.append(QuotaWindow(label: "Weekly (\(label))", usedPercent: usedPercent, resetsAt: resetDate))
            } else {
                shortWindows.append(QuotaWindow(label: "5-Hour (\(label))", usedPercent: usedPercent, resetsAt: resetDate))
            }
        }

        guard !shortWindows.isEmpty || !longWindows.isEmpty else { return nil }

        let geminiShort = shortWindows.filter { $0.label.lowercased().contains("gemini") }
        let geminiLong = longWindows.filter { $0.label.lowercased().contains("gemini") }
        let primary = (geminiShort.isEmpty ? shortWindows : geminiShort).max(by: { $0.usedPercent < $1.usedPercent })
        let secondary = (geminiLong.isEmpty ? longWindows : geminiLong).max(by: { $0.usedPercent < $1.usedPercent })

        return ProviderSnapshot(
            provider: .antigravity,
            status: .ok,
            sourceName: sourceName,
            accountLabel: email ?? DesktopStoreReader.readAntigravityStateDBEmail(),
            planLabel: planName ?? "Antigravity",
            primaryWindow: primary,
            secondaryWindow: secondary,
            extraWindows: [],
            diagnosticTrace: trace
        )
    }
}
