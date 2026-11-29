import AppKit
import SwiftUI

/// Keep the menu-bar app in the Dock while its Settings window is available.
@MainActor
final class SettingsDock: NSObject, NSApplicationDelegate {
    private static weak var settingsWindow: NSWindow?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard let window = Self.settingsWindow else { return true }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return false
    }

    struct WindowProbe: NSViewRepresentable {
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ nsView: Probe, context: Context) {}
    }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(becameKey),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(closing),
                                                   name: NSWindow.willCloseNotification, object: window)
            becameKey()
        }

        @objc private func becameKey() {
            guard let window else { return }
            SettingsDock.settingsWindow = window
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        }

        @objc private func closing(_ notification: Notification) {
            guard let closed = notification.object as? NSWindow, SettingsDock.settingsWindow === closed else { return }
            SettingsDock.settingsWindow = nil
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
