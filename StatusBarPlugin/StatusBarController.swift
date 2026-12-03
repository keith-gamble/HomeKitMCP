import AppKit
import ServiceManagement

@objc(StatusBarController)
class StatusBarController: NSObject, StatusBarBridgeProtocol, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let sessionsItem = NSMenuItem(title: "No sessions", action: nil, keyEquivalent: "")
    private let homeItem = NSMenuItem(title: "Loading HomeKit…", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: nil, keyEquivalent: "")

    /// Runs during launch, before UIKit orders in its default window.
    func suppressWindows() {
        NSApp.setActivationPolicy(.accessory)
        NSWindow.suppressUIKitWindows()
    }

    func setupStatusBar() {
        DispatchQueue.main.async { [weak self] in
            self?.createStatusItem()
        }
    }

    func setSessionCount(_ count: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sessionsItem.title = switch count {
            case 0: "No sessions"
            case 1: "1 session"
            default: "\(count) sessions"
            }
            self.statusItem?.button?.appearsDisabled = count == 0
        }
    }

    func setHomeSummary(_ summary: String) {
        DispatchQueue.main.async { [weak self] in
            self?.homeItem.title = summary
        }
    }

    private func createStatusItem() {
        // Menu bar only: no Dock icon, no app menu.
        NSApp.setActivationPolicy(.accessory)

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "house", accessibilityDescription: "HomeKit MCP")
            image?.isTemplate = true
            button.image = image
            button.appearsDisabled = true
        }

        let menu = NSMenu()
        menu.delegate = self
        sessionsItem.isEnabled = false
        homeItem.isEnabled = false
        menu.addItem(sessionsItem)
        menu.addItem(homeItem)
        menu.addItem(.separator())

        loginItem.target = self
        loginItem.action = #selector(toggleOpenAtLogin)
        menu.addItem(loginItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    /// Closes the hidden window UIKit keeps for its default scene, and stops
    /// macOS from restoring it on the next launch.
    func closeAllWindows() {
        DispatchQueue.main.async { [weak self] in
            for window in NSApp.windows where window !== self?.statusItem?.button?.window {
                window.isRestorable = false
                window.orderOut(nil)
                window.close()
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            NSLog("HomeKitMCP: Open at Login failed: \(error)")
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(self)
    }
}

extension NSWindow {
    /// UIKit on Mac Catalyst always opens a window for its default scene, and
    /// activating the app at launch orders it on screen for a moment. This app has
    /// no UI besides the menu bar, so refuse to order any UIKit window in.
    private static var suppressed = false

    static func suppressUIKitWindows() {
        guard !suppressed else { return }
        suppressed = true
        let original = #selector(NSWindow.order(_:relativeTo:))
        let replacement = #selector(NSWindow.hkmcp_order(_:relativeTo:))
        guard let a = class_getInstanceMethod(NSWindow.self, original),
              let b = class_getInstanceMethod(NSWindow.self, replacement) else { return }
        method_exchangeImplementations(a, b)
    }

    @objc private func hkmcp_order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out, NSStringFromClass(type(of: self)).contains("UINSWindow") {
            alphaValue = 0
            return
        }
        hkmcp_order(place, relativeTo: otherWin)  // swapped: calls the original
    }
}
