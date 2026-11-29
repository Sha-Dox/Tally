import AppKit
import Foundation
import IOKit.pwr_mgt
import Observation
import SwiftUI
import UserNotifications

enum SettingsKey {
    static let threshold = "contextThreshold"
    static let criticalThreshold = "contextCriticalThreshold"
    static let notifyContext = "notifyContext"
    static let notifyPlan = "notifyPlan"
    static let menuBarStyle = "menuBarStyle"
    static let showPlan = "showPlan"
    static let pinnedSessions = "pinnedSessions"
    static let sessionOrder = "sessionOrder"
    static let followClaudeCode = "followClaudeCode"
    static let keepAwake = "keepAwake"
    static let keepAwakeLidClosed = "keepAwakeLidClosed"
    static let lockGlow = "lockGlow"
    static let setupCompleted = "setupCompleted"
    static let notifyDone = "notifyDone"
    static let notifyNeedsYou = "notifyNeedsYou"
    static let showBadge = "showBadge"
}

@MainActor
@Observable
final class AppModel {
    var sessions: [LiveSession] = []
    var plan: PlanState = .loading
    var days: [String: [String: TokenTotals]] = [:]
    var lastUpdated: Date?
    var isScanning = false
    var toast: String?

    @ObservationIgnored private let scanner = UsageScanner()
    let budgets = Budgets()
    let updates = Updates()
    /// Each transcript's main project, so a session sitting in home still
    /// shows the project it's working on.
    private var mainProjects: [String: String] = [:]
    @ObservationIgnored private var contextCache: [String: (modified: Date, reading: ContextReading?, cwd: String?, title: String?)] = [:]
    @ObservationIgnored private var warned: Set<String> = []
    @ObservationIgnored private var planWarned: Set<String> = []
    @ObservationIgnored private var planFetchedAt: Date?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var hadSessions = false
    @ObservationIgnored private var emptySince: Date?
    var pendingCompactions: Set<String> = []

    /// When on, the Mac won't idle-sleep while any session is working.
    var keepAwake = UserDefaults.standard.bool(forKey: SettingsKey.keepAwake) {
        didSet {
            UserDefaults.standard.set(keepAwake, forKey: SettingsKey.keepAwake)
            updateSleepAssertion()
        }
    }
    private(set) var isPreventingSleep = false
    private(set) var isLidSleepDisabled = false
    @ObservationIgnored private var sleepAssertion = IOPMAssertionID(0)
    @ObservationIgnored private var networkAssertion = IOPMAssertionID(0)
    @ObservationIgnored private var lidChangeInFlight = false
    @ObservationIgnored let lockGlow = LockGlow()
    /// Last seen status per session and when its current turn started.
    @ObservationIgnored private var lastStatus: [String: String] = [:]
    @ObservationIgnored private var busySince: [String: Date] = [:]
    /// Sessions that finished a turn since the menu was last opened.
    var unseenDone: Set<String> = []

    /// Something wants your attention: a session is waiting on you, or one
    /// finished since you last looked.
    var needsAttention: Bool {
        sessions.contains(where: \.isWaiting) || !unseenDone.isEmpty
    }

    var threshold: Int {
        let v = UserDefaults.standard.integer(forKey: SettingsKey.threshold)
        return v > 0 ? v : 400_000
    }

    var criticalThreshold: Int {
        let v = UserDefaults.standard.integer(forKey: SettingsKey.criticalThreshold)
        return max(v > 0 ? v : 600_000, threshold)
    }

    /// A colour that shifts smoothly with context size: green when small,
    /// through yellow, reaching orange at the warning level and red at the
    /// critical one.
    func contextColor(_ tokens: Int?) -> Color {
        let t = Double(tokens ?? 0)
        let warn = Double(threshold), crit = Double(criticalThreshold)
        // Hue stops: green 0.36 → orange 0.08 at warn → red 0.0 at crit.
        let hue: Double
        if t <= warn {
            hue = 0.36 - (0.36 - 0.08) * (t / warn)
        } else {
            hue = 0.08 * (1 - min((t - warn) / max(crit - warn, 1), 1))
        }
        return Color(hue: hue, saturation: 0.82, brightness: 0.95)
    }

    /// Only past the warning level, for text and buttons that are neutral otherwise.
    func contextTint(_ tokens: Int?) -> Color? {
        guard let tokens, tokens >= threshold else { return nil }
        return contextColor(tokens)
    }

    var weeklyLimit: PlanLimit? {
        if case .loaded(let limits) = plan { return limits.first { $0.id == "seven_day" } }
        return nil
    }

    init() {
        UserDefaults.standard.register(defaults: [
            SettingsKey.threshold: 400_000,
            SettingsKey.criticalThreshold: 600_000,
            SettingsKey.notifyContext: true,
            SettingsKey.notifyPlan: true,
            SettingsKey.menuBarStyle: MenuBarStyle.percent.rawValue,
            SettingsKey.showPlan: true,
            SettingsKey.keepAwakeLidClosed: true,
            SettingsKey.lockGlow: true,
            SettingsKey.notifyDone: true,
            SettingsKey.notifyNeedsYou: true,
            SettingsKey.showBadge: true,
        ])
        if Demo.isOn {
            Demo.load(into: self)
            return
        }
        Notifier.shared.configure(model: self)
        if !CommandLine.arguments.contains("--render-menu") { updates.start() }
        // Testing aids: `--check-for-updates` checks as if from the menu,
        // `--check-in-background` as the daily check does.
        if CommandLine.arguments.contains("--check-for-updates") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.updates.checkNow() }
        }
        if CommandLine.arguments.contains("--check-in-background") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.updates.checkInBackground() }
        }
        if CommandLine.arguments.contains("--glow-preview") {
            // After launch, once there are screens to cover.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.lockGlow.preview() }
        }

        // Never leave lid-closed sleep disabled: undo a leftover from a crash,
        // and restore it when Tally quits.
        if LidSleep.isOwned { LidSleep.setSleepDisabledSync(false) }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            if LidSleep.isOwned { LidSleep.setSleepDisabledSync(false) }
        }
        refreshSessions()
        Task { await refreshUsage() }
        Task { await refreshPlan(force: true) }

        timers = [
            Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshSessions() }
            },
            Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.refreshUsage() }
            },
            Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                Task { @MainActor in await self?.refreshPlan(force: true) }
            },
        ]
    }

    // MARK: Derived

    var overThreshold: [LiveSession] {
        sessions.filter { ($0.context?.tokens ?? 0) >= threshold }
    }

    var sessionLimit: PlanLimit? {
        if case .loaded(let limits) = plan { return limits.first { $0.id == "five_hour" } }
        return nil
    }

    func totals(onDay date: Date) -> TokenTotals {
        var t = TokenTotals()
        for (_, v) in days[dayKey(date)] ?? [:] { t.add(v) }
        return t
    }


    static let otherSeries = "Other"

    /// Projects the usage chart can color; the rest fold into "Other".
    static let chartSeriesLimit = 7

    /// The last 7 days grouped by project: the week's top projects by name,
    /// everything else folded into "Other".
    var weekByProject: (series: [ProjectUsage], days: [ProjectDay]) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let dates = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }

        var perDay: [Date: [String: TokenTotals]] = [:]
        var weekly: [String: TokenTotals] = [:]
        for date in dates {
            for (path, totals) in days[dayKey(date)] ?? [:] {
                let project = Project.root(of: path)
                perDay[date, default: [:]][project, default: TokenTotals()].add(totals)
                weekly[project, default: TokenTotals()].add(totals)
            }
        }
        let ranked = weekly.sorted { $0.value.total > $1.value.total }
        let top = ranked.prefix(Self.chartSeriesLimit).map(\.key)
        var series = ranked.prefix(Self.chartSeriesLimit).map { ProjectUsage(path: $0.key, totals: $0.value) }
        var other = TokenTotals()
        ranked.dropFirst(Self.chartSeriesLimit).forEach { other.add($0.value) }
        if other.total > 0 { series.append(ProjectUsage(path: Self.otherSeries, totals: other)) }

        // Every bar stacks in the legend's order (biggest project at the
        // bottom, Other on top); dictionary order would reshuffle them.
        var segments: [ProjectDay] = []
        for date in dates {
            let day = perDay[date] ?? [:]
            var stacked = 0
            for project in top {
                guard let totals = day[project], totals.total > 0 else { continue }
                segments.append(ProjectDay(date: date, series: project, start: stacked, tokens: totals.total, cost: totals.cost))
                stacked += totals.total
            }
            var rest = TokenTotals()
            day.filter { !top.contains($0.key) }.values.forEach { rest.add($0) }
            if rest.total > 0 {
                segments.append(ProjectDay(date: date, series: Self.otherSeries, start: stacked, tokens: rest.total, cost: rest.cost))
            }
        }
        return (series, segments)
    }

    var todayByProject: [ProjectUsage] {
        var grouped: [String: TokenTotals] = [:]
        for (path, totals) in days[dayKey(.now)] ?? [:] {
            grouped[Project.root(of: path), default: TokenTotals()].add(totals)
        }
        return grouped
            .map { ProjectUsage(path: $0.key, totals: $0.value) }
            .sorted { $0.totals.total > $1.totals.total }
    }

    func dayKeyString(_ date: Date) -> String { dayKey(date) }

    /// Projects a usage limit can apply to: ones with usage in the last
    /// month, plus folders Claude Code trusts, biggest first.
    var budgetProjects: [String] {
        let cal = Calendar.current
        var totals: [String: Int] = [:]
        for offset in 0..<30 {
            guard let date = cal.date(byAdding: .day, value: -offset, to: .now) else { continue }
            for (key, t) in days[dayKey(date)] ?? [:] where key.hasPrefix("/") {
                let root = Project.root(of: key)
                if Project.isProject(root) { totals[root, default: 0] += t.total }
            }
        }
        return totals.sorted { $0.value > $1.value }.map(\.key)
    }

    private func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: Refresh

    func refreshAll() {
        refreshSessions()
        Task { await refreshUsage() }
        Task { await refreshPlan(force: true) }
    }

    func popoverOpened() {
        guard !Demo.isOn else { return }
        unseenDone.removeAll()
        refreshSessions()
        Task { await refreshPlan(force: false) }
    }

    func refreshSessions() {
        guard !Demo.isOn else { return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: ClaudePaths.sessions, includingPropertiesForKeys: nil)) ?? []
        var found: [LiveSession] = []

        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = raw["pid"] as? Int, let id = raw["sessionId"] as? String,
                  (raw["kind"] as? String ?? "interactive") == "interactive",
                  Processes.isAlive(Int32(pid)) else { continue }

            let cwd = raw["cwd"] as? String ?? NSHomeDirectory()
            // "derived" names (e.g. "mert-36") are placeholders; prefer a real title.
            let userNamed = raw["nameSource"] as? String == "user"
            var session = LiveSession(
                id: id,
                pid: Int32(pid),
                name: raw["name"] as? String ?? String(id.prefix(8)),
                status: raw["status"] as? String ?? "unknown",
                startedAt: Date(timeIntervalSince1970: (raw["startedAt"] as? Double ?? 0) / 1000),
                launchCwd: cwd,
                projectPath: cwd
            )
            session.waitingFor = raw["waitingFor"] as? String
            if let existing = sessions.first(where: { $0.id == id && $0.pid == session.pid }) {
                session.rexBlock = existing.rexBlock
                session.transcriptURL = existing.transcriptURL
            } else {
                session.rexBlock = Processes.environment(of: session.pid)["REX_BLOCK"]
            }
            if session.transcriptURL == nil { session.transcriptURL = TranscriptReader.url(forSession: id) }

            if let url = session.transcriptURL {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if let cached = contextCache[url.path], cached.modified == modified {
                    session.context = cached.reading
                    if let c = cached.cwd { session.projectPath = c }
                    if let t = cached.title, !userNamed { session.name = t }
                } else {
                    let (reading, latestCwd) = TranscriptReader.latestContext(at: url)
                    let title = TranscriptReader.latestTitle(at: url)
                    contextCache[url.path] = (modified, reading, latestCwd, title)
                    session.context = reading
                    if let c = latestCwd { session.projectPath = c }
                    if let t = title, !userNamed { session.name = t }
                }
            }
            if !Project.isProject(Project.root(of: session.projectPath)),
               let path = session.transcriptURL?.path, let main = mainProjects[path] {
                session.projectPath = main
            }
            found.append(session)
        }

        sessions = orderedSessions(found)
        lastUpdated = .now
        trackTurns()
        updateSleepAssertion()
        quitIfClaudeCodeStopped()
        pendingCompactions.formIntersection(Set(found.map(\.id)))
        for session in found where session.isIdle && pendingCompactions.contains(session.id) {
            compact(session)
        }
        checkContextWarnings()
    }

    func refreshUsage() async {
        guard !Demo.isOn else { return }
        guard !isScanning else { return }
        isScanning = true
        days = await scanner.scan()
        mainProjects = await scanner.mainProjects()
        isScanning = false
        // Plan-based limits need fresh plan numbers; this is rate-limited to once a minute.
        if budgets.usesPlan { await refreshPlan(force: false) }
        budgets.evaluate(self)
    }

    func refreshPlan(force: Bool) async {
        guard !Demo.isOn else { return }
        guard UserDefaults.standard.bool(forKey: SettingsKey.showPlan) || budgets.usesPlan else { return }
        if !force, let at = planFetchedAt, Date.now.timeIntervalSince(at) < 60 { return }
        planFetchedAt = .now
        guard let result = await PlanUsageClient.fetch() else {
            // Transient failure: keep the last good numbers if there are any.
            if case .loaded = plan { return }
            plan = .unavailable("Couldn't reach Anthropic. Retrying shortly.")
            return
        }
        plan = result
        checkPlanWarnings()
        budgets.evaluate(self)
    }

    /// With "Open and quit with Claude Code" on, quit once the last session
    /// has been gone for a while. Only after sessions were seen, so a launch at
    /// login or by hand keeps Tally open until Claude Code has run.
    private func quitIfClaudeCodeStopped() {
        if !sessions.isEmpty {
            hadSessions = true
            emptySince = nil
            return
        }
        guard hadSessions, UserDefaults.standard.bool(forKey: SettingsKey.followClaudeCode) else { return }
        let since = emptySince ?? .now
        emptySince = since
        if Date.now.timeIntervalSince(since) >= 30 { NSApp.terminate(nil) }
    }

    /// While a session is working: holds idle-sleep and network power
    /// assertions (dropped by the system if Tally quits), and, if set up,
    /// disables lid-closed sleep, which assertions alone can't prevent.
    func updateSleepAssertion() {
        let needed = keepAwake && sessions.contains(where: \.isBusy)
        if needed, !isPreventingSleep {
            let name = "Claude Code is working" as CFString
            let level = IOPMAssertionLevel(kIOPMAssertionLevelOn)
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, level, name, &sleepAssertion)
            // Keeps network connectivity up alongside the CPU.
            IOPMAssertionCreateWithName(kIOPMAssertNetworkClientActive as CFString, level, name, &networkAssertion)
            isPreventingSleep = result == kIOReturnSuccess
        } else if !needed, isPreventingSleep {
            IOPMAssertionRelease(sleepAssertion)
            IOPMAssertionRelease(networkAssertion)
            isPreventingSleep = false
        }
        lockGlow.update(keepAwake: keepAwake, working: needed && isPreventingSleep)

        // Lid closed: stop below 15% battery so a Mac in a bag can't run flat.
        let battery = LidSleep.batteryLevelOnBattery
        let wantLid = needed && LidSleep.isSetUp
            && UserDefaults.standard.bool(forKey: SettingsKey.keepAwakeLidClosed)
            && (battery ?? 100) >= 15
        guard wantLid != isLidSleepDisabled, !lidChangeInFlight else { return }
        lidChangeInFlight = true
        Task {
            if await LidSleep.setSleepDisabled(wantLid) { isLidSleepDisabled = wantLid }
            lidChangeInFlight = false
        }
    }

    // MARK: Warnings

    /// Turns status changes into "done" and "needs you" alerts. A turn has to
    /// run for 30 seconds to count as done, so quick back-and-forth stays quiet.
    private func trackTurns() {
        let defaults = UserDefaults.standard
        let first = lastStatus.isEmpty
        for session in sessions {
            let previous = lastStatus[session.id]
            lastStatus[session.id] = session.status
            if session.isBusy {
                if busySince[session.id] == nil { busySince[session.id] = .now }
                unseenDone.remove(session.id)
            }
            // Don't alert about states that existed before Tally launched.
            guard !first, let previous, previous != session.status else { continue }

            if session.isWaiting, defaults.bool(forKey: SettingsKey.notifyNeedsYou) {
                Notifier.shared.sessionNeedsYou(session)
            }
            if session.isIdle, previous == "busy" || previous == "waiting" {
                let started = busySince.removeValue(forKey: session.id)
                let duration = started.map { Date.now.timeIntervalSince($0) } ?? 0
                if duration >= 30 {
                    unseenDone.insert(session.id)
                    if defaults.bool(forKey: SettingsKey.notifyDone) {
                        Notifier.shared.sessionDone(session, after: duration)
                    }
                }
            }
        }
        let live = Set(sessions.map(\.id))
        lastStatus = lastStatus.filter { live.contains($0.key) }
        busySince = busySince.filter { live.contains($0.key) }
        unseenDone.formIntersection(live)
    }

    private func checkContextWarnings() {
        let over = Set(overThreshold.map(\.id))
        // Re-arm once a session drops back under the threshold (e.g. after /compact).
        warned.formIntersection(over)
        guard UserDefaults.standard.bool(forKey: SettingsKey.notifyContext) else { return }
        for session in overThreshold where !warned.contains(session.id) {
            warned.insert(session.id)
            Notifier.shared.contextWarning(for: session, threshold: threshold)
        }
    }

    private func checkPlanWarnings() {
        guard UserDefaults.standard.bool(forKey: SettingsKey.notifyPlan), case .loaded(let limits) = plan else { return }
        for limit in limits where limit.percent >= 90 {
            let key = "\(limit.id)-\(limit.resetsAt?.timeIntervalSince1970 ?? 0)"
            guard !planWarned.contains(key) else { continue }
            planWarned.insert(key)
            Notifier.shared.planWarning(limit)
        }
    }

    // MARK: Controls

    func session(withID id: String) -> LiveSession? { sessions.first { $0.id == id } }

    func show(_ session: LiveSession) {
        guard let block = session.rexBlock else { return }
        Task { await Rex.focus(block: block) }
    }

    /// Compacts now if the session is idle; otherwise waits for it to finish
    /// its turn so the command doesn't land in the middle of a prompt.
    func compact(_ session: LiveSession) {
        guard session.canControl else { return }
        if session.isIdle {
            pendingCompactions.remove(session.id)
            send("/compact", to: session, confirmation: "Compacting \(session.projectName)…")
        } else {
            pendingCompactions.insert(session.id)
            flash("Will compact \(session.projectName) when it's idle")
        }
    }

    func send(_ text: String, to session: LiveSession, confirmation: String? = nil) {
        guard let block = session.rexBlock, !text.isEmpty else { return }
        Task {
            let ok = await Rex.send(text, to: block)
            flash(ok ? (confirmation ?? "Sent to \(session.name)") : "Couldn't reach that terminal.")
        }
    }

    func interrupt(_ session: LiveSession) {
        guard let block = session.rexBlock else { return }
        Task {
            let ok = await Rex.press("escape", in: block)
            flash(ok ? "Interrupted \(session.name)" : "Couldn't reach that terminal.")
        }
    }

    func end(_ session: LiveSession) {
        if session.canControl, session.isIdle {
            send("/exit", to: session, confirmation: "Ended \(session.name)")
        } else {
            kill(session.pid, SIGTERM)
            flash("Ended \(session.name)")
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            refreshSessions()
        }
    }

    // MARK: Session order

    private var sessionOrder: [String] {
        UserDefaults.standard.stringArray(forKey: SettingsKey.sessionOrder) ?? []
    }

    private func orderedSessions(_ sessions: [LiveSession]) -> [LiveSession] {
        let pins = pinned
        let order = sessionOrder
        return sessions.sorted { a, b in
            let lhs = pins.firstIndex(of: a.id).map { (0, $0) }
                ?? order.firstIndex(of: a.id).map { (1, $0) } ?? (2, 0)
            let rhs = pins.firstIndex(of: b.id).map { (0, $0) }
                ?? order.firstIndex(of: b.id).map { (1, $0) } ?? (2, 0)
            if lhs != rhs { return lhs < rhs }
            return (a.startedAt, a.pid) < (b.startedAt, b.pid)
        }
    }

    enum SessionMove: Int, CaseIterable {
        case up = -1, down = 1
        var title: String { self == .up ? "Move Up" : "Move Down" }
        var symbol: String { self == .up ? "arrow.up" : "arrow.down" }
    }

    private func moveIndices(_ session: LiveSession, _ direction: SessionMove) -> (Int, Int)? {
        guard let from = sessions.firstIndex(where: { $0.id == session.id }) else { return nil }
        let to = from + direction.rawValue
        guard sessions.indices.contains(to), isPinned(session) == isPinned(sessions[to]) else { return nil }
        return (from, to)
    }

    func canMove(_ session: LiveSession, _ direction: SessionMove) -> Bool {
        moveIndices(session, direction) != nil
    }

    func move(_ session: LiveSession, _ direction: SessionMove) {
        guard let (from, to) = moveIndices(session, direction) else { return }
        let movingPin = isPinned(session)
        let pins = Set(pinned)
        var reordered = sessions
        reordered.swapAt(from, to)
        if !Demo.isOn {
            let ids = reordered.map(\.id).filter { pins.contains($0) == movingPin }
            UserDefaults.standard.set(ids, forKey: movingPin ? SettingsKey.pinnedSessions : SettingsKey.sessionOrder)
        }
        withAnimation(.smooth) { sessions = reordered }
    }

    var pinned: [String] {
        UserDefaults.standard.stringArray(forKey: SettingsKey.pinnedSessions) ?? []
    }

    func isPinned(_ session: LiveSession) -> Bool { pinned.contains(session.id) }

    func togglePin(_ session: LiveSession) {
        var pins = pinned
        if let i = pins.firstIndex(of: session.id) { pins.remove(at: i) } else { pins.append(session.id) }
        // Forget pins for sessions that are no longer running.
        let live = Set(sessions.map(\.id))
        pins.removeAll { !live.contains($0) }
        UserDefaults.standard.set(pins, forKey: SettingsKey.pinnedSessions)
        withAnimation(.smooth) { refreshSessions() }
    }

    func resumeCommand(for session: LiveSession) -> String {
        // Claude Code finds a session's transcript from the folder it started in.
        let dir = "'" + session.launchCwd.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "cd \(dir) && claude --resume \(session.id)"
    }

    func copyResumeCommand(_ session: LiveSession) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(resumeCommand(for: session), forType: .string)
        flash("Copied resume command")
    }

    func revealTranscript(_ session: LiveSession) {
        guard let url = session.transcriptURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func flash(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toast == message { toast = nil }
        }
    }
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case percent, context, icon
    var id: String { rawValue }
    var title: String {
        switch self {
        case .percent: "Plan usage (5h · 7d)"
        case .context: "Largest context"
        case .icon: "Icon only"
        }
    }
}

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private weak var model: AppModel?
    private let center = UNUserNotificationCenter.current()

    func configure(model: AppModel) {
        self.model = model
        center.delegate = self
        let compact = UNNotificationAction(identifier: "compact", title: "Compact Now")
        let show = UNNotificationAction(identifier: "show", title: "Show Session", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "context", actions: [compact, show], intentIdentifiers: []),
            UNNotificationCategory(identifier: "session", actions: [show], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func contextWarning(for session: LiveSession, threshold: Int) {
        let content = UNMutableNotificationContent()
        content.title = "\(session.projectName) is over \(Format.tokens(threshold)) context"
        content.body = "\(session.name) is at \(Format.tokens(session.context?.tokens ?? 0)) tokens. Compacting keeps replies fast and focused."
        content.sound = .default
        content.categoryIdentifier = "context"
        content.userInfo = ["session": session.id]
        center.add(UNNotificationRequest(identifier: "context-\(session.id)", content: content, trigger: nil))
    }

    func sessionDone(_ session: LiveSession, after duration: TimeInterval) {
        let f = DateComponentsFormatter()
        f.allowedUnits = duration >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .abbreviated
        post("done-\(session.id)", session: session,
             title: "\(session.projectName) is done",
             body: "\(session.name) finished after \(f.string(from: duration) ?? "a while").")
    }

    func sessionNeedsYou(_ session: LiveSession) {
        let reason = session.waitingFor.map { " (\($0))" } ?? ""
        post("waiting-\(session.id)", session: session,
             title: "\(session.projectName) needs you",
             body: "\(session.name) is waiting for your input\(reason).")
    }

    private func post(_ id: String, session: LiveSession, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "session"
        content.userInfo = ["session": session.id]
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func planWarning(_ limit: PlanLimit) {
        let content = UNMutableNotificationContent()
        content.title = "\(limit.title) limit at \(Int(limit.percent))%"
        content.body = Format.resets(limit.resetsAt) ?? ""
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "plan-\(limit.id)", content: content, trigger: nil))
    }

    func updateAvailable(version: String) {
        let content = UNMutableNotificationContent()
        content.title = "Tally \(version) is available"
        content.body = "Click to see what's new and update."
        content.userInfo = ["update": version]
        center.add(UNNotificationRequest(identifier: "update-\(version)", content: content, trigger: nil))
    }

    func budgetStopped(_ status: BudgetStatus) {
        let content = UNMutableNotificationContent()
        content.title = "Stopped \(status.projectName)"
        content.body = (status.stoppedBecause ?? "Limit reached").prefix(1).uppercased() + (status.stoppedBecause ?? "").dropFirst()
            + ". Resume it from Tally's menu."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "budget-\(status.id)", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        if response.notification.request.content.userInfo["update"] != nil {
            await MainActor.run { self.model?.updates.showWindow() }
            return
        }
        guard let id = response.notification.request.content.userInfo["session"] as? String else { return }
        await MainActor.run {
            guard let model = self.model, let session = model.session(withID: id) else { return }
            switch action {
            case "compact": model.compact(session)
            default: model.show(session)
            }
        }
    }
}
