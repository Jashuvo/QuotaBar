import Foundation

struct CommandResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int32
    let timedOut: Bool
}

enum ShellRunner {
    private static let pathLock = NSLock()
    private static var cachedLoginPath: String?
    private static var didProbeLoginPath = false

    private static func resolveLoginShellPath() -> String? {
        let alreadyChecked: (done: Bool, path: String?) = pathLock.withLock { (didProbeLoginPath, cachedLoginPath) }
        if alreadyChecked.done { return alreadyChecked.path }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", "printf '%s' \"$PATH\""]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        var resolved: String?
        do {
            try proc.run()
            let sem = DispatchSemaphore(value: 0)
            proc.terminationHandler = { _ in sem.signal() }
            if sem.wait(timeout: .now() + 2.0) == .timedOut {
                proc.terminate()
            } else {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let str, !str.isEmpty { resolved = str }
            }
        } catch {}

        pathLock.withLock {
            didProbeLoginPath = true
            cachedLoginPath = resolved
        }
        return resolved
    }

    static var enrichedEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var extraPaths = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.volta/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "\(home)/bin"
        ]

        let nvmBase = "\(home)/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmBase) {
            for version in versions.sorted().reversed() {
                extraPaths.append("\(nvmBase)/\(version)/bin")
            }
        }

        let currentPath = env["PATH"] ?? ""
        let loginPath = resolveLoginShellPath() ?? ""
        let existingParts = (loginPath.split(separator: ":") + currentPath.split(separator: ":")).map(String.init)
        var merged: [String] = []
        var seen = Set<String>()
        for path in existingParts + extraPaths where !path.isEmpty {
            if seen.insert(path).inserted {
                merged.append(path)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    static func findExecutable(named name: String, envOverrideKey: String? = nil) -> String? {
        let fm = FileManager.default
        if let envOverrideKey,
           let explicit = ProcessInfo.processInfo.environment[envOverrideKey],
           !explicit.isEmpty,
           fm.isExecutableFile(atPath: explicit) {
            return explicit
        }

        let pathString = enrichedEnvironment["PATH"] ?? ""
        for dir in pathString.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func run(
        executablePath: String,
        arguments: [String] = [],
        stdinData: Data? = nil,
        timeout: TimeInterval = 10.0,
        environment: [String: String]? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments
                process.environment = environment ?? enrichedEnvironment

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                var stdinPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    stdinPipe = pipe
                }

                let lock = NSLock()
                var didTimeout = false
                let semaphore = DispatchSemaphore(value: 0)

                process.terminationHandler = { _ in
                    semaphore.signal()
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1,
                        timedOut: false
                    ))
                    return
                }

                if let stdinData, let stdinPipe {
                    stdinPipe.fileHandleForWriting.write(stdinData)
                    try? stdinPipe.fileHandleForWriting.close()
                }

                var outData = Data()
                var errData = Data()
                let ioGroup = DispatchGroup()

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }

                ioGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    ioGroup.leave()
                }

                let waitResult = semaphore.wait(timeout: .now() + timeout)
                if waitResult == .timedOut {
                    lock.lock()
                    didTimeout = true
                    lock.unlock()
                    if process.isRunning {
                        process.terminate()
                        usleep(150_000)
                        if process.isRunning {
                            kill(process.processIdentifier, SIGKILL)
                        }
                    }
                    _ = semaphore.wait(timeout: .now() + 1.0)
                }

                _ = ioGroup.wait(timeout: .now() + 1.0)

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                let code = process.isRunning ? -1 : process.terminationStatus

                continuation.resume(returning: CommandResult(
                    stdout: stdout,
                    stderr: stderr,
                    exitCode: code,
                    timedOut: didTimeout
                ))
            }
        }
    }
}
