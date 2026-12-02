import CommonCrypto
import Foundation
import SQLite3

enum DesktopStoreReader {
    // MARK: - Claude Desktop App Cookies (Chromium SQLite + Claude Safe Storage)

    struct ClaudeDesktopSession: Sendable {
        let sessionKey: String
        let lastActiveOrg: String?
    }

    private static let cacheLock = NSLock()
    private static var cachedAESKey: Data?
    private static var cachedCookieMTime: Date?
    private static var cachedSession: ClaudeDesktopSession?
    private static var cachedOrgMeta: [String: (orgId: String, email: String?, planLabel: String)] = [:]

    static func readClaudeDesktopSession(trace: inout [String]) async -> ClaudeDesktopSession? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let cookiePaths = [
            "\(home)/Library/Application Support/Claude/Cookies",
            "\(home)/Library/Application Support/Claude/Network/Cookies"
        ]

        guard let dbPath = cookiePaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            trace.append("Claude Desktop: Cookies DB not found")
            return nil
        }

        // Fast path: check BOTH Cookies and Cookies-wal modification times so account switches are detected immediately
        let mainMTime = (try? FileManager.default.attributesOfItem(atPath: dbPath))?[.modificationDate] as? Date
        let walMTime = (try? FileManager.default.attributesOfItem(atPath: dbPath + "-wal"))?[.modificationDate] as? Date
        let mtime = [mainMTime, walMTime].compactMap { $0 }.max()
        let cachedLookup: (session: ClaudeDesktopSession?, key: Data?) = cacheLock.withLock {
            if let mtime, let prevMTime = cachedCookieMTime, mtime == prevMTime, let prevSession = cachedSession {
                return (prevSession, cachedAESKey)
            }
            return (nil, cachedAESKey)
        }
        if let prevSession = cachedLookup.session {
            trace.append("Claude Desktop: reused cached session")
            return prevSession
        }

        // Fetch "Claude Safe Storage" password from macOS Keychain only once per app launch
        let aesKey: Data
        if let existingKey = cachedLookup.key {
            aesKey = existingKey
        } else {
            let kc = await ShellRunner.run(
                executablePath: "/usr/bin/security",
                arguments: ["find-generic-password", "-s", "Claude Safe Storage", "-w"],
                timeout: 5.0
            )
            guard kc.exitCode == 0 else {
                trace.append("Claude Desktop: Keychain `Claude Safe Storage` exit \(kc.exitCode)")
                return nil
            }
            let safePassword = kc.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safePassword.isEmpty, let derived = deriveChromiumKey(password: safePassword) else {
                trace.append("Claude Desktop: failed to derive AES key")
                return nil
            }
            aesKey = derived
            cacheLock.withLock { cachedAESKey = derived }
        }

        guard let rows = queryClaudeCookies(dbPath: dbPath) else {
            trace.append("Claude Desktop: failed reading SQLite cookies")
            return nil
        }

        var sessionKey: String?
        var lastActiveOrg: String?

        for (name, plainValue, encryptedValue) in rows {
            let resolved: String?
            if !plainValue.isEmpty {
                resolved = plainValue
            } else if !encryptedValue.isEmpty {
                resolved = decryptChromiumCookie(encryptedValue, key: aesKey)
            } else {
                resolved = nil
            }

            guard let raw = resolved, !raw.isEmpty else { continue }

            if name == "sessionKey" {
                if let range = raw.range(of: "sk-ant-sid") {
                    sessionKey = String(raw[range.lowerBound...]).trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
                } else {
                    sessionKey = stripPossibleHashPrefix(raw)
                }
            } else if name == "lastActiveOrg" {
                lastActiveOrg = extractUUID(from: raw) ?? stripPossibleHashPrefix(raw)
            }
        }

        if let key = sessionKey, !key.isEmpty {
            let session = ClaudeDesktopSession(sessionKey: key, lastActiveOrg: lastActiveOrg)
            cacheLock.withLock {
                cachedCookieMTime = mtime
                cachedSession = session
            }
            trace.append("Claude Desktop: decrypted sessionKey" + (lastActiveOrg != nil ? " + org" : ""))
            return session
        }

        trace.append("Claude Desktop: no sessionKey cookie found (sign in to Claude app)")
        return nil
    }

    private static func queryClaudeCookies(dbPath: String) -> [(name: String, value: String, encrypted: Data)]? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar_claude_cookies_\(UUID().uuidString).sqlite")
        let tempWAL = URL(fileURLWithPath: tempURL.path + "-wal")
        let tempSHM = URL(fileURLWithPath: tempURL.path + "-shm")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.removeItem(at: tempWAL)
            try? FileManager.default.removeItem(at: tempSHM)
        }

        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: dbPath), to: tempURL)
            if FileManager.default.fileExists(atPath: dbPath + "-wal") {
                try? FileManager.default.copyItem(at: URL(fileURLWithPath: dbPath + "-wal"), to: tempWAL)
            }
            if FileManager.default.fileExists(atPath: dbPath + "-shm") {
                try? FileManager.default.copyItem(at: URL(fileURLWithPath: dbPath + "-shm"), to: tempSHM)
            }
        } catch {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT name, value, encrypted_value
        FROM cookies
        WHERE host_key LIKE '%claude.ai' AND name IN ('sessionKey', 'lastActiveOrg')
        ORDER BY last_access_utc DESC;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var results: [(String, String, Data)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let val = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            var enc = Data()
            if let blob = sqlite3_column_blob(stmt, 2) {
                let len = Int(sqlite3_column_bytes(stmt, 2))
                if len > 0 {
                    enc = Data(bytes: blob, count: len)
                }
            }
            results.append((name, val, enc))
        }
        return results
    }

    private static func deriveChromiumKey(password: String) -> Data? {
        let salt = Data("saltysalt".utf8)
        let passwordData = Data(password.utf8)
        var derived = Data(count: kCCKeySizeAES128)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                        1003,
                        derivedBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        kCCKeySizeAES128
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }

    private static func decryptChromiumCookie(_ encrypted: Data, key: Data) -> String? {
        guard encrypted.count > 3 else { return nil }
        let prefix = String(data: encrypted.prefix(3), encoding: .ascii)
        let cipherData: Data
        if prefix == "v10" || prefix == "v11" {
            cipherData = encrypted.dropFirst(3)
        } else {
            cipherData = encrypted
        }
        guard !cipherData.isEmpty else { return nil }

        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        let outCapacity = cipherData.count + kCCBlockSizeAES128
        var outBuffer = Data(count: outCapacity)
        var outLength: size_t = 0

        let status = outBuffer.withUnsafeMutableBytes { outBytes in
            cipherData.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            inBytes.baseAddress,
                            cipherData.count,
                            outBytes.baseAddress,
                            outCapacity,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess, outLength > 0 else { return nil }
        let decrypted = outBuffer.prefix(outLength)
        // Try UTF-8 directly, or strip 32-byte Chromium v24+ domain SHA256 prefix
        if let str = String(data: decrypted, encoding: .utf8) {
            return str
        }
        if decrypted.count > 32, let str = String(data: decrypted.dropFirst(32), encoding: .utf8) {
            return str
        }
        // Fallback: extract printable ASCII tail
        let ascii = decrypted.map { ($0 >= 0x20 && $0 <= 0x7E) ? Character(UnicodeScalar($0)) : Character(" ") }
        return String(ascii)
    }

    private static func stripPossibleHashPrefix(_ raw: String) -> String {
        if raw.count > 32 {
            let dropped = String(raw.dropFirst(32)).trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
            if !dropped.isEmpty && dropped.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
                return dropped
            }
        }
        return raw.trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
    }

    private static func extractUUID(from text: String) -> String? {
        let pattern = #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    // MARK: - Antigravity Desktop / IDE state.vscdb OAuth Token

    static func readAntigravityStateDBToken(trace: inout [String]) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/Library/Application Support/Antigravity/User/globalStorage/state.vscdb",
            "\(home)/Library/Application Support/Antigravity IDE/User/globalStorage/state.vscdb"
        ]

        for dbPath in candidates where FileManager.default.fileExists(atPath: dbPath) {
            if let rawVal = queryStateDBValue(dbPath: dbPath, key: "antigravityUnifiedStateSync.oauthToken") {
                if let token = extractGoogleAccessToken(fromEncodedState: rawVal) {
                    trace.append("Antigravity state.vscdb: extracted OAuth token")
                    return token
                }
                trace.append("Antigravity state.vscdb: row found but no ya29 token decoded")
            }
        }
        return nil
    }

    /// Reads the active Google account email from ~/.gemini/*, Antigravity's `state.vscdb`,
    /// or Google OAuth JWT `id_token` payloads so the Antigravity card always shows who's signed in.
    static func readAntigravityStateDBEmail() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let emailPattern = #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
        guard let regex = try? NSRegularExpression(pattern: emailPattern) else { return nil }

        func firstValidEmail(in text: String) -> String? {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                guard let r = Range(match.range, in: text) else { continue }
                let email = String(text[r])
                let lower = email.lowercased()
                if !lower.hasSuffix(".gserviceaccount.com") && !lower.hasPrefix("noreply@") && !lower.contains("example.com") {
                    return email
                }
            }
            return nil
        }

        func extractEmailFromJSONOrJWT(_ data: Data) -> String? {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["active", "email", "userEmail", "user_email", "account", "login"] {
                    if let val = json[key] as? String, let e = firstValidEmail(in: val) { return e }
                }
                if let idToken = (json["id_token"] as? String) ?? (json["idToken"] as? String) {
                    let parts = idToken.split(separator: ".")
                    if parts.count >= 2 {
                        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                        while b64.count % 4 != 0 { b64.append("=") }
                        if let payloadData = Data(base64Encoded: b64),
                           let payloadStr = String(data: payloadData, encoding: .utf8),
                           let e = firstValidEmail(in: payloadStr) {
                            return e
                        }
                    }
                }
            }
            if let str = String(data: data, encoding: .utf8), let e = firstValidEmail(in: str) {
                return e
            }
            return nil
        }

        // 1. Scan small JSON auth files in ~/.gemini and ~/.config/antigravity
        let dirsToScan = [
            "\(home)/.gemini",
            "\(home)/.gemini/antigravity",
            "\(home)/.config/antigravity",
            "\(home)/.antigravity"
        ]
        for dir in dirsToScan {
            if let files = try? FileManager.default.contentsOfDirectory(atPath: dir) {
                for file in files where file.hasSuffix(".json") {
                    let path = "\(dir)/\(file)"
                    let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
                    guard size > 0 && size < 131_072,
                          let data = FileManager.default.contents(atPath: path) else { continue }
                    if let e = extractEmailFromJSONOrJWT(data) {
                        return e
                    }
                }
            }
        }

        // 2. Query Antigravity Desktop / IDE state.vscdb across auth/account/email keys
        let dbPaths = [
            "\(home)/Library/Application Support/Antigravity/User/globalStorage/state.vscdb",
            "\(home)/Library/Application Support/Antigravity IDE/User/globalStorage/state.vscdb"
        ]
        for dbPath in dbPaths where FileManager.default.fileExists(atPath: dbPath) {
            for raw in queryStateDBAuthValues(dbPath: dbPath) {
                if let e = firstValidEmail(in: raw) { return e }
                if let d = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters),
                   let e = firstValidEmail(in: printableASCII(from: d)) {
                    return e
                }
            }
        }
        return nil
    }

    private static func queryStateDBAuthValues(dbPath: String) -> [String] {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar_ag_auth_\(UUID().uuidString).vscdb")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard (try? FileManager.default.copyItem(at: URL(fileURLWithPath: dbPath), to: tempURL)) != nil else { return [] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT value FROM ItemTable WHERE lower(key) LIKE '%auth%' OR lower(key) LIKE '%account%' OR lower(key) LIKE '%email%' OR lower(key) LIKE '%user%' OR lower(key) LIKE '%antigravity%' LIMIT 40;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cStr = sqlite3_column_text(stmt, 0) {
                let s = String(cString: cStr)
                if !s.isEmpty && s.count < 65_536 {
                    out.append(s)
                }
            }
        }
        return out
    }

    private static func queryStateDBValue(dbPath: String, key: String) -> String? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar_ag_state_\(UUID().uuidString).vscdb")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: dbPath), to: tempURL)
        } catch {
            return nil
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, (key as NSString).utf8String, -1, nil)
        if sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) {
            return String(cString: cStr)
        }
        return nil
    }

    static func extractGoogleAccessToken(fromEncodedState raw: String) -> String? {
        // Direct scan first
        if let direct = matchYa29Token(in: raw) {
            return direct
        }
        // Layer 1 base64 decode
        guard let outerData = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines), options: .ignoreUnknownCharacters) else {
            return nil
        }
        let outerASCII = printableASCII(from: outerData)
        if let token = matchYa29Token(in: outerASCII) {
            return token
        }
        // Layer 2 base64 decode on long base64-like substrings inside protobuf
        let b64Pattern = #"[A-Za-z0-9+/=_-]{60,}"#
        if let regex = try? NSRegularExpression(pattern: b64Pattern) {
            let range = NSRange(outerASCII.startIndex..<outerASCII.endIndex, in: outerASCII)
            for match in regex.matches(in: outerASCII, range: range) {
                guard let r = Range(match.range, in: outerASCII) else { continue }
                let candidate = String(outerASCII[r])
                if let innerData = Data(base64Encoded: candidate, options: .ignoreUnknownCharacters) {
                    let innerASCII = printableASCII(from: innerData)
                    if let token = matchYa29Token(in: innerASCII) {
                        return token
                    }
                }
            }
        }
        return nil
    }

    private static func printableASCII(from data: Data) -> String {
        String(data.map { ($0 >= 0x20 && $0 <= 0x7E) ? Character(UnicodeScalar($0)) : Character(" ") })
    }

    private static func matchYa29Token(in text: String) -> String? {
        let pattern = #"ya29\.[A-Za-z0-9._-]{20,}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range, in: text) else {
            return nil
        }
        return String(text[r])
    }

    struct ClaudeDesktopUsageResult: Sendable {
        let data: Data
        let email: String?
        let planLabel: String
    }

    static func fetchClaudeDesktopUsage(
        session: ClaudeDesktopSession,
        fallbackEmail: String?,
        trace: inout [String]
    ) async -> ClaudeDesktopUsageResult? {
        var orgId = session.lastActiveOrg
        var email = fallbackEmail
        var planLabel = "Claude"

        // Reuse cached org metadata for the same sessionKey (cuts Claude network requests in half!)
        if let cached = cacheLock.withLock({ cachedOrgMeta[session.sessionKey] }) {
            orgId = cached.orgId
            email = cached.email ?? fallbackEmail
            planLabel = cached.planLabel
            trace.append("Claude Desktop: reused cached org metadata")
        } else if let orgsData = await claudeDesktopGet("https://claude.ai/api/organizations", sessionKey: session.sessionKey, trace: &trace, tag: "organizations"),
                  let orgs = try? JSONSerialization.jsonObject(with: orgsData) as? [[String: Any]] {
            let selected = orgs.first(where: { ($0["uuid"] as? String) == orgId }) ?? orgs.first
            if let selected {
                orgId = (selected["uuid"] as? String) ?? orgId
                if let name = selected["name"] as? String, name.contains("@") {
                    email = name
                }
                if let tier = selected["rate_limit_tier"] as? String {
                    let lower = tier.lowercased()
                    if lower.contains("max") {
                        planLabel = "Claude Max"
                    } else if lower.contains("pro") {
                        planLabel = "Claude Pro"
                    } else if lower.contains("team") {
                        planLabel = "Claude Team"
                    }
                }
                if let resolvedOrgId = orgId, !resolvedOrgId.isEmpty {
                    cacheLock.withLock {
                        cachedOrgMeta[session.sessionKey] = (resolvedOrgId, email, planLabel)
                    }
                }
            }
        }

        guard let activeOrgId = orgId, !activeOrgId.isEmpty else {
            trace.append("Claude Desktop: could not resolve organization UUID")
            return nil
        }

        guard let usageData = await claudeDesktopGet(
            "https://claude.ai/api/organizations/\(activeOrgId)/usage",
            sessionKey: session.sessionKey,
            trace: &trace,
            tag: "usage"
        ) else {
            // Invalidate cached org metadata if usage call fails (e.g. session rotated)
            cacheLock.withLock { _ = cachedOrgMeta.removeValue(forKey: session.sessionKey) }
            return nil
        }

        return ClaudeDesktopUsageResult(data: usageData, email: email, planLabel: planLabel)
    }

    private static func claudeDesktopGet(
        _ urlString: String,
        sessionKey: String,
        trace: inout [String],
        tag: String
    ) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        if let cookie = HTTPCookie(properties: [
            .domain: ".claude.ai",
            .path: "/",
            .name: "sessionKey",
            .value: sessionKey,
            .secure: "TRUE"
        ]) {
            config.httpCookieStorage?.setCookie(cookie)
        }
        let urlSession = URLSession(configuration: config)
        defer { urlSession.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            trace.append("Claude Desktop /\(tag): HTTP \(code)")
            return code == 200 ? data : nil
        } catch {
            trace.append("Claude Desktop /\(tag): \(error.localizedDescription)")
            return nil
        }
    }
}
