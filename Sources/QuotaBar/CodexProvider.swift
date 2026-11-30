import Foundation

struct CodexProvider: Sendable {
    private static let whamUsageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    func fetch() async -> ProviderSnapshot {
        var trace: [String] = []

        // Fast path: lightweight local ~/.codex/auth.json -> single HTTPS GET (zero subprocesses!)
        if let auth = readLocalCodexAuth() {
            trace.append("Found ~/.codex/auth.json")
            if let apiSnapshot = await fetchViaWhamAPI(
                accessToken: auth.accessToken,
                accountId: auth.accountId,
                email: auth.email,
                trace: &trace
            ) {
                return apiSnapshot
            }
        }

        // Fallback: codex app-server JSON-RPC only when local OAuth API isn't available
        if let codexPath = ShellRunner.findExecutable(named: "codex", envOverrideKey: "CODEX_PATH") {
            trace.append("Found codex CLI at \(codexPath)")
            if let rpcSnapshot = await fetchViaAppServer(codexPath: codexPath, trace: &trace) {
                return rpcSnapshot
            }
        } else {
            trace.append("codex binary not found on PATH")
        }

        if ShellRunner.findExecutable(named: "codex", envOverrideKey: "CODEX_PATH") != nil {
            return ProviderSnapshot(
                provider: .codex,
                status: .needsAuth,
                sourceName: "Codex CLI",
                statusMessage: "Could not read Codex quota. Run `codex login` in Terminal and refresh.",
                diagnosticTrace: trace
            )
        }

        return ProviderSnapshot(
            provider: .codex,
            status: .notInstalled,
            sourceName: "Codex CLI",
            statusMessage: "Codex CLI not found. Install `@openai/codex` and sign in via `codex login`.",
            diagnosticTrace: trace
        )
    }

    private func fetchViaAppServer(codexPath: String, trace: inout [String]) async -> ProviderSnapshot? {
        let requests = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"QuotaBar","version":"1.1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized","params":{}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"account/read","params":{}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"account/rateLimits/read","params":{}}"#
        ].joined(separator: "\n") + "\n"

        guard let stdinData = requests.data(using: .utf8) else { return nil }

        var result = await ShellRunner.run(
            executablePath: codexPath,
            arguments: ["app-server", "--listen", "stdio://"],
            stdinData: stdinData,
            timeout: 8.0
        )

        if result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result = await ShellRunner.run(
                executablePath: codexPath,
                arguments: ["app-server"],
                stdinData: stdinData,
                timeout: 8.0
            )
        }

        trace.append("codex app-server: exit \(result.exitCode), timeout \(result.timedOut)")
        return Self.parseAppServerOutput(result.stdout, trace: trace)
    }

    static func parseAppServerOutput(_ stdout: String, trace: [String] = []) -> ProviderSnapshot? {
        var accountEmail: String?
        var planType: String?
        var rateLimitsResult: [String: Any]?

        for line in stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }

            let id = obj["id"] as? Int
            if id == 2, let res = obj["result"] as? [String: Any] {
                let account = (res["account"] as? [String: Any]) ?? res
                accountEmail = (account["email"] as? String) ?? accountEmail
                planType = (account["planType"] as? String)
                    ?? (account["plan_type"] as? String)
                    ?? planType
            } else if id == 3, let res = obj["result"] as? [String: Any] {
                rateLimitsResult = res
            }
        }

        guard let rateLimitsResult else { return nil }
        return parseRateLimitsDictionary(
            rateLimitsResult,
            accountEmail: accountEmail,
            planFallback: planType,
            sourceName: "Codex app-server",
            trace: trace
        )
    }

    private func fetchViaWhamAPI(
        accessToken: String,
        accountId: String?,
        email: String?,
        trace: inout [String]
    ) async -> ProviderSnapshot? {
        var request = URLRequest(url: Self.whamUsageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("QuotaBar/1.1", forHTTPHeaderField: "User-Agent")
        if let accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            trace.append("wham/usage: HTTP \(code)")
            if code == 401 || code == 403 {
                return ProviderSnapshot(
                    provider: .codex,
                    status: .needsAuth,
                    sourceName: "Codex OAuth",
                    accountLabel: email,
                    statusMessage: "Codex session expired. Run `codex login` to refresh.",
                    diagnosticTrace: trace
                )
            }
            guard code == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return Self.parseRateLimitsDictionary(
                json,
                accountEmail: email,
                planFallback: nil,
                sourceName: "Codex OAuth API",
                trace: trace
            )
        } catch {
            trace.append("wham/usage error: \(error.localizedDescription)")
            return nil
        }
    }

    static func parseRateLimitsDictionary(
        _ root: [String: Any],
        accountEmail: String?,
        planFallback: String?,
        sourceName: String,
        trace: [String] = []
    ) -> ProviderSnapshot? {
        let container = (root["rateLimits"] as? [String: Any])
            ?? (root["rate_limit"] as? [String: Any])
            ?? root

        let primaryDict = (container["primary"] as? [String: Any])
            ?? (container["primary_window"] as? [String: Any])
        let secondaryDict = (container["secondary"] as? [String: Any])
            ?? (container["secondary_window"] as? [String: Any])

        let primary = parseCodexWindow(primaryDict, fallbackLabel: "5-Hour Window")
        let secondary = parseCodexWindow(secondaryDict, fallbackLabel: "Weekly Window")

        var extras: [QuotaWindow] = []
        if let reviewContainer = (root["code_review_rate_limit"] as? [String: Any]) ?? (root["codeReviewRateLimit"] as? [String: Any]),
           let reviewPrimary = (reviewContainer["primary_window"] as? [String: Any]) ?? (reviewContainer["primary"] as? [String: Any]),
           let reviewWindow = parseCodexWindow(reviewPrimary, fallbackLabel: "Code Review") {
            extras.append(reviewWindow)
        }

        let planRaw = (root["plan_type"] as? String)
            ?? (root["planType"] as? String)
            ?? (container["planType"] as? String)
            ?? planFallback
        let planLabel = planRaw.map { "ChatGPT \($0.capitalized)" }

        var detailNote: String?
        if let credits = root["credits"] as? [String: Any],
           let hasCredits = credits["has_credits"] as? Bool, hasCredits {
            if let unlimited = credits["unlimited"] as? Bool, unlimited {
                detailNote = "Credits: Unlimited"
            } else if let balance = credits["balance"] as? String, !balance.isEmpty {
                detailNote = "Credits: \(balance)"
            } else if let balanceNum = credits["balance"] as? Double {
                detailNote = String(format: "Credits: $%.2f", balanceNum)
            }
        }

        guard primary != nil || secondary != nil || !extras.isEmpty else {
            return nil
        }

        return ProviderSnapshot(
            provider: .codex,
            status: .ok,
            sourceName: sourceName,
            accountLabel: accountEmail,
            planLabel: planLabel ?? "Codex",
            primaryWindow: primary,
            secondaryWindow: secondary,
            extraWindows: extras,
            statusMessage: detailNote,
            diagnosticTrace: trace
        )
    }

    private static func parseCodexWindow(_ dict: [String: Any]?, fallbackLabel: String) -> QuotaWindow? {
        guard let dict else { return nil }
        let percent: Double?
        if let p = dict["usedPercent"] as? Double {
            percent = p
        } else if let p = dict["used_percent"] as? Double {
            percent = p
        } else if let p = dict["usedPercent"] as? Int {
            percent = Double(p)
        } else if let p = dict["used_percent"] as? Int {
            percent = Double(p)
        } else {
            percent = nil
        }

        guard let usedPercent = percent else { return nil }

        let mins = (dict["windowDurationMins"] as? Int)
            ?? (dict["limit_window_seconds"] as? Int).map { $0 / 60 }

        let label: String
        if let mins {
            if mins >= 10_000 {
                label = "Weekly Limit"
            } else if mins >= 60 {
                label = "\(mins / 60)-Hour Limit"
            } else {
                label = "\(mins)-Min Limit"
            }
        } else {
            label = fallbackLabel
        }

        var resetDate = DateParsing.parseFlexibleDate(dict["resetsAt"] ?? dict["reset_at"])
        if resetDate == nil, let resetAfter = (dict["reset_after_seconds"] as? Double) ?? (dict["reset_after_seconds"] as? Int).map(Double.init) {
            resetDate = Date().addingTimeInterval(resetAfter)
        }

        return QuotaWindow(label: label, usedPercent: usedPercent, resetsAt: resetDate)
    }

    private func readLocalCodexAuth() -> (accessToken: String, accountId: String?, email: String?)? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "\(home)/.codex"
        let authPath = "\(codexHome)/auth.json"
        guard let data = FileManager.default.contents(atPath: authPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let tokens = (json["tokens"] as? [String: Any]) ?? json
        guard let accessToken = (tokens["access_token"] as? String) ?? (tokens["accessToken"] as? String),
              !accessToken.isEmpty else {
            return nil
        }

        let accountId = (tokens["account_id"] as? String) ?? (tokens["accountId"] as? String)
        let email = (json["email"] as? String) ?? (tokens["email"] as? String)
        return (accessToken, accountId, email)
    }
}
