import AppKit
import IOKit.pwr_mgt
import QuartzCore

/// While Keep Awake is on and the screen is locked (or the screen saver is
/// on), a soft glow pulses around the screen edges, so you can tell from
/// across the room that coffee mode is on. While Claude is working, on
/// power, the display also stays lit so the glow stays visible.
@MainActor
final class LockGlow {
    private var keepAwake = false
    private var working = false
    private var locked = LockGlow.screenIsLocked
    private var saverRunning = false
    private var windows: [NSWindow] = []
    private var displayAssertion = IOPMAssertionID(0)
    private var holdingDisplay = false

    init() {
        let distributed = DistributedNotificationCenter.default()
        let events: [(String, (LockGlow) -> Void)] = [
            ("com.apple.screenIsLocked", { $0.locked = true }),
            ("com.apple.screenIsUnlocked", { $0.locked = false; $0.saverRunning = false }),
            ("com.apple.screensaver.didstart", { $0.saverRunning = true }),
            ("com.apple.screensaver.didstop", { $0.saverRunning = false }),
        ]
        for (name, apply) in events {
            distributed.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self)
                    self.refresh()
                }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.windows.isEmpty else { return }
                self.hide()
                self.refresh()
            }
        }
    }

    /// Whether Keep Awake is on, and whether it's holding the Mac up for a
    /// working session.
    func update(keepAwake: Bool, working: Bool) {
        self.keepAwake = keepAwake
        self.working = working
        refresh()
    }

    private var wanted: Bool {
        keepAwake && (locked || saverRunning) && UserDefaults.standard.bool(forKey: SettingsKey.lockGlow)
    }

    private func refresh() {
        if wanted, windows.isEmpty { show() } else if !wanted, !windows.isEmpty { hide() }
        // Keep the display on while Claude works; otherwise, and on battery,
        // it sleeps on its usual schedule.
        let holdDisplay = wanted && working && LidSleep.batteryLevelOnBattery == nil
        if holdDisplay, !holdingDisplay {
            holdingDisplay = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                         IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                         "Claude Code is working (screen glow)" as CFString,
                                                         &displayAssertion) == kIOReturnSuccess
        } else if !holdDisplay, holdingDisplay {
            IOPMAssertionRelease(displayAssertion)
            holdingDisplay = false
        }
    }

    /// Shows the glow for a few seconds without locking, to see what it looks like.
    func preview(seconds: Double = 8) {
        guard windows.isEmpty, !NSScreen.screens.isEmpty else { return }
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, !self.wanted else { return }
            self.hide()
        }
    }

    private func show() {
        for screen in NSScreen.screens {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.canBecomeVisibleWithoutLogin = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.animationBehavior = .none
            window.contentView = GlowView(frame: NSRect(origin: .zero, size: screen.frame.size), screen: screen)
            window.setFrame(screen.frame, display: false)
            window.orderFrontRegardless()
            LockScreenSpace.shared.add(window)
            windows.append(window)
        }
    }

    private func hide() {
        for window in windows {
            LockScreenSpace.shared.remove(window)
            window.orderOut(nil)
        }
        windows = []
    }

    static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}

/// The glow: a soft orange haze inside the screen edges whose opacity
/// breathes. Core Animation runs the pulse, so it costs no CPU.
final class GlowView: NSView {
    init(frame: NSRect, screen: NSScreen? = nil) {
        super.init(frame: frame)
        wantsLayer = true
        let glow = CAShapeLayer()
        glow.frame = bounds
        // A frame around the screen whose shadow falls inward over the edges.
        let outer = bounds.insetBy(dx: -80, dy: -80)
        // Opposite windings leave a hole even under the shadow's non-zero rule.
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: outer.maxX, y: outer.minY),
                                CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: outer.minX, y: outer.maxY)])
        path.closeSubpath()
        let top = bounds.maxY
        path.move(to: CGPoint(x: bounds.minX, y: bounds.minY))
        path.addLine(to: CGPoint(x: bounds.minX, y: top))
        if let screen, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // Auxiliary areas flank the camera housing; only their widths
            // matter, since this path is in view coordinates. The notch is
            // filled solid, so it's drawn a little inside the housing with
            // generous corners: none of the fill lands on visible pixels and
            // only its soft shadow shows around the notch.
            let inset: CGFloat = 2
            let start = bounds.minX + left.width + inset
            let end = bounds.maxX - right.width - inset
            let depth = screen.safeAreaInsets.top - inset
            if start > bounds.minX, end < bounds.maxX, end > start, depth > 0, depth < bounds.height {
                let bottom = top - depth
                let radius = min(10, depth / 2, (end - start) / 2)
                path.addLine(to: CGPoint(x: start, y: top))
                path.addArc(tangent1End: CGPoint(x: start, y: bottom), tangent2End: CGPoint(x: end, y: bottom), radius: radius)
                path.addArc(tangent1End: CGPoint(x: end, y: bottom), tangent2End: CGPoint(x: end, y: top), radius: radius)
                path.addLine(to: CGPoint(x: end, y: top))
            }
        }
        path.addLine(to: CGPoint(x: bounds.maxX, y: top))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY))
        path.closeSubpath()
        glow.path = path
        glow.fillRule = .evenOdd
        let orange = NSColor.systemOrange.cgColor
        glow.fillColor = orange
        glow.shadowColor = orange
        glow.shadowOffset = .zero
        glow.shadowRadius = 28
        glow.shadowOpacity = 1
        glow.shadowPath = path
        glow.opacity = 0.25

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.2
        pulse.toValue = 0.75
        pulse.duration = 2.2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(pulse, forKey: "pulse")
        layer?.addSublayer(glow)
    }

    required init?(coder: NSCoder) { nil }
}

/// The lock screen sits above every normal window level. A window server
/// space with a high absolute level is the one place a window can show over
/// it (the same technique other lock-screen overlays use). It's private
/// SkyLight API, looked up at runtime, so if it's ever missing the glow just
/// stays behind the lock screen.
@MainActor
private final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> UInt64
    private typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Int32

    private let connection: Int32
    private let space: UInt64
    private let addWindows: AddWindows?
    private let removeWindows: RemoveWindows?

    private init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func load<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let main = load("SLSMainConnectionID", as: MainConnection.self),
              let create = load("SLSSpaceCreate", as: SpaceCreate.self),
              let setLevel = load("SLSSpaceSetAbsoluteLevel", as: SetLevel.self),
              let showSpaces = load("SLSShowSpaces", as: ShowSpaces.self) else {
            connection = 0; space = 0; addWindows = nil; removeWindows = nil
            return
        }
        connection = main()
        space = create(connection, 1, 0)
        _ = setLevel(connection, space, 400)
        _ = showSpaces(connection, [space] as CFArray)
        addWindows = load("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindows.self)
        removeWindows = load("SLSRemoveWindowsFromSpaces", as: RemoveWindows.self)
    }

    func add(_ window: NSWindow) {
        guard space != 0 else { return }
        _ = addWindows?(connection, space, [window.windowNumber] as CFArray, 7)
    }

    func remove(_ window: NSWindow) {
        guard space != 0 else { return }
        _ = removeWindows?(connection, [window.windowNumber] as CFArray, [space] as CFArray)
    }
}
