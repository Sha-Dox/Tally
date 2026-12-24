import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Whether the menu panel is on screen. Endless animations stop while it
    /// isn't: closing the panel only hides its window, and SwiftUI would keep
    /// rendering them every frame.
    @Entry var panelVisible = true
}

/// Reports whether the window it sits in can be seen.
struct WindowVisibilityProbe: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateNSView(_ nsView: Probe, context: Context) { nsView.onChange = onChange }

    final class Probe: NSView {
        var onChange: (Bool) -> Void
        private var last: Bool?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(update),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            update()
        }

        @objc private func update() {
            // After the current layout pass, so it never changes state mid-update.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                let visible = window.occlusionState.contains(.visible)
                guard visible != self.last else { return }
                self.last = visible
                self.onChange(visible)
            }
        }
    }
}
