import AppKit
import SwiftUI

/// Shows the `--demo` menu on a gradient in a window above everything, for
/// README screenshots, and prints the screen rect to capture (top-left
/// origin, points) as `x,y,w,h`.
@MainActor
enum ReadmeShot {
    private static var window: NSWindow?

    /// The lock-screen glow over a clock-only lock screen, as it looks on a Mac.
    static func showGlow() {
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 960, height: 600)
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.hasShadow = false
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        let host = NSHostingView(rootView: LockScreen())
        host.frame = container.bounds
        container.addSubview(host)
        container.addSubview(GlowView(frame: container.bounds))
        window.contentView = container
        window.orderFrontRegardless()
        self.window = window
        print("\(Int(window.frame.minX)),\(Int(screen.frame.maxY - window.frame.maxY)),\(Int(size.width)),\(Int(size.height))")
        fflush(stdout)
    }

    static func show(dark: Bool, model: AppModel) {
        guard let screen = NSScreen.main else { return }
        let size = NSSize(width: 368 + 2 * 64, height: screen.visibleFrame.height - 24)
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.visibleFrame.minY + 12)
        let window = NSWindow(contentRect: NSRect(origin: origin, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .screenSaver
        window.hasShadow = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // `--offset N` scrolls the menu up N points, for its lower half.
        let offset = CommandLine.arguments.firstIndex(of: "--offset").flatMap { Double(CommandLine.arguments[$0 + 1]) } ?? 0
        window.contentView = NSHostingView(rootView: Backdrop(dark: dark, offset: offset) { MenuContent().environment(model) })
        window.orderFrontRegardless()
        self.window = window
        let top = screen.frame.maxY - window.frame.maxY
        print("\(Int(window.frame.minX)),\(Int(top)),\(Int(size.width)),\(Int(size.height))")
        fflush(stdout)
    }
}

/// The menu panel in Liquid Glass, floating on a soft gradient.
private struct Backdrop<Content: View>: View {
    let dark: Bool
    let offset: Double
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: dark
                           ? [Color(red: 0.16, green: 0.11, blue: 0.26), Color(red: 0.42, green: 0.17, blue: 0.10)]
                           : [Color(red: 1.0, green: 0.80, blue: 0.62), Color(red: 0.70, green: 0.80, blue: 1.0)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .shadow(color: .black.opacity(dark ? 0.45 : 0.15), radius: 24, y: 12)
                .padding(.top, 40)
                .offset(y: -offset)
        }
        .clipped()
    }
}

private struct LockScreen: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.10), Color(red: 0.10, green: 0.07, blue: 0.12)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 2) {
                Text("Friday, 27 November").font(.system(size: 22, weight: .medium))
                Text("9:41").font(.system(size: 120, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.bottom, 120)
        }
    }
}
