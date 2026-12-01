import AppKit
import Combine
import SwiftUI

@main
struct QuotaBarMain {
    private static var retainedDelegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var hostingController: NSHostingController<PopoverView>?
    private var store: UsageStore!
    private var hudController: FloatingHUDController!
    private var cancellables = Set<AnyCancellable>()
    private var globalMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var themeObserver: NSObjectProtocol?
    private var hotKey: GlobalHotKey?
    private var menuBarMinuteTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = UsageStore()
        hudController = FloatingHUDController(store: store)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            MenuBarLabelRenderer.update(button: button, store: store)
        }

        // Listen only to macOS Dark/Light theme changes (eliminates 99% CPU KVO feedback loop on statusItem.button)
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let btn = self.statusItem.button else { return }
                MenuBarLabelRenderer.update(button: btn, store: self.store)
            }
        }

        // Keep popover lightweight: SwiftUI view is only mounted while popover is visible
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        store.$snapshots
            .combineLatest(store.$settings)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in
                guard let self else { return }
                if let button = self.statusItem.button {
                    MenuBarLabelRenderer.update(button: button, store: self.store)
                }
                if self.popover.isShown {
                    let newSize = self.currentPopoverSize()
                    if self.popover.contentSize != newSize {
                        self.popover.contentSize = newSize
                        self.hostingController?.preferredContentSize = newSize
                    }
                }
            }
            .store(in: &cancellables)

        // Low-power 60s timer with generous tolerance to keep menu bar countdowns fresh
        let t = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let btn = self.statusItem.button else { return }
                MenuBarLabelRenderer.update(button: btn, store: self.store)
            }
        }
        t.tolerance = 15.0
        menuBarMinuteTimer = t

        hotKey = GlobalHotKey { [weak self] in
            Task { @MainActor [weak self] in
                self?.togglePopover(nil)
            }
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            self.popover.performClose(nil)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if event.keyCode == 53 {
                self.popover.performClose(nil)
                return nil
            }
            if event.modifierFlags.contains(.command) {
                let key = event.charactersIgnoringModifiers?.lowercased()
                if key == "r" {
                    self.store.refreshNow(forceAll: true)
                    return nil
                } else if key == "p" {
                    self.hudController.toggle()
                    return nil
                } else if key == "h" && event.modifierFlags.contains(.shift) {
                    self.store.settings.privacyMode.toggle()
                    return nil
                }
            }
            return event
        }
    }

    func popoverDidClose(_ notification: Notification) {
        // Unmount SwiftUI hierarchy completely when hidden so zero TimelineViews/animations run
        popover.contentViewController = nil
        hostingController = nil
    }

    private func currentPopoverSize() -> NSSize {
        let count = max(1, store.settings.enabledProviders.count)
        let width: CGFloat = count >= 3 ? 588 : (count == 2 ? 472 : 360)
        return NSSize(width: width, height: 464)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let themeObserver { DistributedNotificationCenter.default().removeObserver(themeObserver) }
        menuBarMinuteTimer?.invalidate()
        hotKey = nil
    }

    @objc private func handleStatusBarClick(_ sender: AnyObject?) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: "Refresh Quotas", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let hudTitle = hudController.isVisible ? "Hide Floating HUD" : "Show Floating HUD"
        let hudItem = NSMenuItem(title: hudTitle, action: #selector(menuToggleHUD), keyEquivalent: "p")
        hudItem.target = self
        menu.addItem(hudItem)

        menu.addItem(.separator())

        let styleMenu = NSMenu()
        for mode in MenuBarDisplayMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(menuSelectStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (store.settings.displayMode == mode) ? .on : .off
            styleMenu.addItem(item)
        }
        let styleRoot = NSMenuItem(title: "Menu Bar Style", action: nil, keyEquivalent: "")
        styleRoot.submenu = styleMenu
        menu.addItem(styleRoot)

        let windowMenu = NSMenu()
        for win in MenuBarWindowPreference.allCases {
            let item = NSMenuItem(title: win.title, action: #selector(menuSelectWindow(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = win.rawValue
            item.state = (store.settings.menuBarWindow == win) ? .on : .off
            windowMenu.addItem(item)
        }
        let windowRoot = NSMenuItem(title: "Menu Bar Window", action: nil, keyEquivalent: "")
        windowRoot.submenu = windowMenu
        menu.addItem(windowRoot)

        let privacyItem = NSMenuItem(
            title: store.settings.privacyMode ? "Show Account Emails" : "Privacy Mode (Mask Emails)",
            action: #selector(menuTogglePrivacy),
            keyEquivalent: ""
        )
        privacyItem.target = self
        menu.addItem(privacyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit QuotaBar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuRefresh() {
        store.refreshNow(forceAll: true)
    }

    @objc private func menuToggleHUD() {
        hudController.toggle()
    }

    @objc private func menuSelectStyle(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let mode = MenuBarDisplayMode(rawValue: raw) {
            store.settings.displayMode = mode
        }
    }

    @objc private func menuSelectWindow(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let pref = MenuBarWindowPreference(rawValue: raw) {
            store.settings.menuBarWindow = pref
        }
    }

    @objc private func menuTogglePrivacy() {
        store.settings.privacyMode.toggle()
    }

    @objc private func menuQuit() {
        NSApplication.shared.terminate(nil)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            let size = currentPopoverSize()
            let hc = NSHostingController(
                rootView: PopoverView(store: store, onToggleHUD: { [weak self] in
                    self?.hudController.toggle()
                })
            )
            hc.preferredContentSize = size
            hc.view.wantsLayer = true
            hc.view.layer?.backgroundColor = NSColor.clear.cgColor
            hostingController = hc
            popover.contentViewController = hc
            popover.contentSize = size

            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeFirstResponder(nil)
            NSApp.activate(ignoringOtherApps: true)
            if let last = store.lastRefreshDate, Date().timeIntervalSince(last) > 60 {
                store.refreshNow(forceAll: true)
            }
        }
    }
}
