import Foundation

/// Zero-CPU macOS kqueue (`DispatchSource`) watcher for local Claude, Antigravity,
/// and Codex session directories — triggers a debounced refresh ~1.8s after any
/// account switch without polling.
final class SessionWatcher {
    private var sources: [DispatchSourceFileSystemObject] = []
    private var fileDescriptors: [Int32] = []
    private var debounceWorkItem: DispatchWorkItem?
    private let queue = DispatchQueue(label: "com.quotabar.sessionwatcher", qos: .utility)
    private let onSessionChanged: () -> Void

    init(onSessionChanged: @escaping () -> Void) {
        self.onSessionChanged = onSessionChanged
        startWatching()
    }

    deinit {
        stop()
    }

    private func startWatching() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidateDirs = [
            "\(home)/Library/Application Support/Claude",
            "\(home)/Library/Application Support/Claude/Network",
            "\(home)/Library/Application Support/Antigravity/User/globalStorage",
            "\(home)/Library/Application Support/Antigravity IDE/User/globalStorage",
            ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "\(home)/.codex"
        ]

        var seen = Set<String>()
        for dir in candidateDirs where FileManager.default.fileExists(atPath: dir) && seen.insert(dir).inserted {
            let fd = open(dir, O_EVTONLY)
            guard fd >= 0 else { continue }
            fileDescriptors.append(fd)

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .extend],
                queue: queue
            )
            source.setEventHandler { [weak self] in
                self?.scheduleDebouncedCallback()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            sources.append(source)
        }
    }

    private func scheduleDebouncedCallback() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async {
                self?.onSessionChanged()
            }
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
        fileDescriptors.removeAll()
    }
}
