import Charts
import SwiftUI
import UniformTypeIdentifiers

struct MenuContent: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SettingsKey.showPlan) private var showPlan = true
    private var panel = PanelPreferences()
    @State private var middleHeight: CGFloat?
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var screenHeight: CGFloat?
    @State private var isVisible = true

    private var heightLimit: CGFloat {
        min(CGFloat(panel.height.rawValue), screenHeight ?? .infinity)
    }

    /// What's left for the scrolling middle once the header and footer fit.
    private var scrollLimit: CGFloat {
        max(120, heightLimit - headerHeight - footerHeight)
    }

    // ImageRenderer can't draw AppKit-backed scroll views or drag and drop.
    // Render the same stack directly in the developer snapshot instead.
    var rendersSnapshot = false

    /// Everything between the header and the footer.
    private var middle: some View {
        VStack(alignment: .leading, spacing: 12) {
            UpdateBanner()
            BudgetBanner()
            if panel.contextBanner && !model.overThreshold.isEmpty { WarningBanner() }
            if showPlan { PlanSection() }
            if panel.sessionRows > 0 { SessionsSection(visibleRows: panel.sessionRows) }
            if panel.usage != .hidden {
                TodaySection(expanded: panel.usage == .detailed).id(panel.usage)
            }
        }
    }

    var body: some View {
        if rendersSnapshot {
            GlassEffectContainer(spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Header()
                    middle
                    Footer()
                }
                .padding(14)
            }
            .frame(width: 368)
            .environment(\.rendersMenuSnapshot, true)
        } else {
            livePanel
        }
    }

    /// The header and footer stay put; only the middle scrolls once the
    /// panel reaches its height limit. Each part has its own glass container
    /// so the scroll view clips the middle's glass.
    private var livePanel: some View {
        VStack(spacing: 0) {
            GlassEffectContainer(spacing: 12) { Header() }
                .padding([.horizontal, .top], 14)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
            ScrollView {
                GlassEffectContainer(spacing: 12) { middle }
                    .padding(.horizontal, 14)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { middleHeight = $0 }
            }
            .scrollIndicators(.visible)
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .frame(height: min(middleHeight ?? scrollLimit, scrollLimit))
            GlassEffectContainer(spacing: 12) { Footer() }
                .padding([.horizontal, .bottom], 14)
                .padding(.top, 12)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { footerHeight = $0 }
        }
        .frame(width: 368)
        .overlay(alignment: .bottom) {
            if let toast = model.toast {
                Text(toast)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 58)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: model.toast)
        .animation(.smooth, value: model.overThreshold.map(\.id))
        .environment(\.panelVisible, isVisible)
        .background { WindowVisibilityProbe { isVisible = $0 }.frame(width: 0, height: 0) }
        .onAppear {
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            screenHeight = screen.map { max(1, $0.visibleFrame.height - 24) }
            model.popoverOpened()
        }
    }
}

// MARK: - Header & footer

private struct Header: View {
    @Environment(AppModel.self) private var model
    @Environment(\.panelVisible) private var panelVisible

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude Code")
                    .font(.title3.weight(.semibold))
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                model.keepAwake.toggle()
            } label: {
                Image(systemName: model.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .foregroundStyle(model.keepAwake ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    .symbolEffect(.pulse, isActive: panelVisible && model.isPreventingSleep)
                    .contentTransition(.symbolEffect(.replace))
            }
            .help(model.keepAwake ? "Keep awake is on: your Mac won't sleep while Claude is working" : "Keep your Mac awake while Claude is working")
            .accessibilityLabel("Keep awake while Claude is working")
            .accessibilityValue(model.keepAwake ? "On" : "Off")
            Button {
                model.refreshAll()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: panelVisible && model.isScanning)
            }
            .help("Refresh")
            .accessibilityLabel("Refresh")
            SettingsButton()
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
    }

    private var subtitle: String {
        if model.isScanning && model.days.isEmpty { return "Reading transcripts…" }
        let live = model.sessions.count
        var sessions = live == 1 ? "1 live session" : "\(live) live sessions"
        if model.isLidSleepDisabled {
            sessions += " · awake, lid too"
        } else if model.isPreventingSleep {
            sessions += " · keeping awake"
        }
        guard let updated = model.lastUpdated else { return sessions }
        return "\(sessions) · updated \(updated.formatted(.relative(presentation: .named)))"
    }
}

private struct SettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: "settings")
            NSApp.activate()
        } label: {
            Image(systemName: "gearshape")
        }
        .keyboardShortcut(",")
        .help("Settings")
        .accessibilityLabel("Settings")
    }
}

private struct Footer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            Button("Check for Updates…") { model.updates.checkNow() }
                .disabled(!model.updates.canCheck)
            Spacer()
            Button("Quit Tally") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.glass)
        .controlSize(.large)
    }
}

// MARK: - Sections

struct SectionCard<Content: View, Accessory: View>: View {
    let title: String
    var contentPadding: CGFloat = 12
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, contentPadding: CGFloat = 12, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.contentPadding = contentPadding
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                accessory
            }
            .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(contentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.fill.quinary, in: .rect(cornerRadius: 14))
        }
    }
}

private struct WarningBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let over = model.overThreshold
        let color = model.contextColor(over.compactMap(\.context?.tokens).max())
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(color)
                .symbolEffect(.pulse, options: .repeat(3))
            VStack(alignment: .leading, spacing: 2) {
                Text(over.count == 1 ? "\(over[0].projectName) is over \(Format.tokens(model.threshold))" : "\(over.count) sessions are over \(Format.tokens(model.threshold))")
                    .font(.callout.weight(.semibold))
                Text(model.billedPerToken ? "Compact to keep replies fast and costs down." : "Compact to keep replies fast and limits intact.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if over.count == 1, over[0].canControl {
                Button("Compact") { model.compact(over[0]) }
                    .buttonStyle(.glassProminent)
                    .tint(color)
            }
        }
        .padding(12)
        .glassEffect(.regular.tint(color.opacity(0.18)), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

private struct PlanSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .noLimits(let why) = model.plan {
            SpendSection(why: why)
        } else {
            limits
        }
    }

    private var limits: some View {
        SectionCard("Plan Limits") {
            switch model.plan {
            case .loading:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading…").foregroundStyle(.secondary)
                }
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .loaded(let limits):
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(limits) { LimitRow(limit: $0) }
                }
            case .noLimits:
                EmptyView()
            }
        }
    }
}

/// In place of plan limits when there are none: spend at API prices, which
/// is roughly the bill on an API key or a cloud provider.
private struct SpendSection: View {
    @Environment(AppModel.self) private var model
    let why: NoLimits

    var body: some View {
        let cal = Calendar.current
        let week = cal.date(byAdding: .day, value: -6, to: .now) ?? .now
        let month = cal.dateInterval(of: .month, for: .now)?.start ?? .now
        SectionCard("Spend") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    Stat(value: Format.cost(model.totals(onDay: .now).cost), label: "today")
                    Stat(value: Format.cost(model.cost(since: week)), label: "last 7 days")
                    Stat(value: Format.cost(model.cost(since: month)), label: "this month")
                }
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var note: String {
        switch why {
        case .perToken(let source):
            "Claude Code runs on \(source), so there are no 5-hour or weekly limits. Estimated from your transcripts at Anthropic API prices."
        case .unlimitedPlan:
            "Your plan reports no 5-hour or weekly limits. Costs are at API prices; your plan isn't billed per token."
        }
    }
}

private struct LimitRow: View {
    @Environment(AppModel.self) private var model
    let limit: PlanLimit

    var body: some View {
        let pace = model.pace(for: limit)
        // Red when it fills within the hour, orange when it fills before the reset.
        let warning: Color? = pace?.fullAt.map { $0.timeIntervalSinceNow < 3600 ? .red : .orange }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.title).font(.callout.weight(.medium))
                Spacer()
                Text("\(Int(limit.percent.rounded()))%")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            MeterBar(fraction: limit.percent / 100, tint: tint)
            HStack(alignment: .firstTextBaseline) {
                if let resets = Format.resets(limit.resetsAt) { Text(resets) }
                Spacer(minLength: 8)
                if let pace {
                    Text(pace.isIdle ? "Idle" : "\(Format.pace(pace.multiple)) pace")
                        .monospacedDigit()
                        .foregroundStyle(warning.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
                        .help("Filling at \(Format.pace(pace.multiple)) the steady pace. At 1× it reaches 100% right at the reset.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let full = pace?.fullAt, let warning {
                Label("Full around \(Format.clock(full)) at this pace", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(warning)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch limit.percent {
        case 90...: .red
        case 70...: .orange
        default: .accentColor
        }
    }
}

extension EnvironmentValues {
    /// Set in the `--render-menu` snapshot, which can't draw drag and drop.
    @Entry var rendersMenuSnapshot = false
}

private struct SessionsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.rendersMenuSnapshot) private var rendersSnapshot
    let visibleRows: Int
    @State private var expanded = false
    @State private var draggedSessionID: String?

    private var hiddenCount: Int { max(0, model.sessions.count - visibleRows) }

    var body: some View {
        SectionCard("Sessions", contentPadding: 0) {
            Menu {
                ForEach(AppModel.SessionSort.allCases, id: \.self) { sort in
                    Toggle(sort.title, isOn: Binding(
                        get: { model.sessionSort == sort },
                        set: { if $0 { model.setSessionSort(sort) } }
                    ))
                }
            } label: {
                Label(model.sessionSort.title, systemImage: "arrow.up.arrow.down")
                    .font(.caption)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Sort sessions")
            .accessibilityValue(model.sessionSort.title)
            .help("Sort sessions")
        } content: {
            if model.sessions.isEmpty {
                ContentUnavailableView {
                    Label("No Live Sessions", systemImage: "terminal")
                } description: {
                    Text("Start Claude Code in a terminal and it shows up here.")
                }
                .controlSize(.small)
                .padding(12)
            } else {
                VStack(spacing: 0) {
                    let rows = expanded ? model.sessions[...] : model.sessions.prefix(visibleRows)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, session in
                        if index > 0 { Divider().padding(.vertical, 8) }
                        // One row type in every sort, so switching sorts keeps
                        // a row's state, like a message draft.
                        SessionRow(session: session, makeDragItem: model.sessionSort == .manual && !rendersSnapshot ? { dragItem(for: session) } : nil)
                            .modifier(SessionDropTarget(model: model, target: session, draggedID: $draggedSessionID))
                    }
                    if hiddenCount > 0 {
                        Divider().padding(.vertical, 8)
                        Button {
                            withAnimation(.smooth(duration: 0.2)) { expanded.toggle() }
                        } label: {
                            Label(expanded ? "Show fewer sessions" : "Show \(hiddenCount) more",
                                  systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.regular)
                    }
                }
                .padding(12)
                .onChange(of: hiddenCount) { if hiddenCount == 0 { expanded = false } }
                .onHover { model.holdsSessionOrder = $0 }
                .onDisappear { model.holdsSessionOrder = false }
            }
        }
    }

    private func dragItem(for session: LiveSession) -> NSItemProvider {
        draggedSessionID = session.id
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.tallySessionOrder.identifier, visibility: .ownProcess) { completion in
            completion(Data(), nil)
            return nil
        }
        return provider
    }
}

extension UTType {
    /// A session being dragged to a new place in the list. The payload is
    /// empty; the list knows which session it is.
    static let tallySessionOrder = UTType(exportedAs: "com.mert.tally.session-order", conformingTo: .data)
}

/// Takes a dragged session in Manual. In the other sorts it never accepts
/// a drop, since `canDropSession` is false outside Manual.
private struct SessionDropTarget: ViewModifier {
    @Environment(\.rendersMenuSnapshot) private var rendersSnapshot
    let model: AppModel
    let target: LiveSession
    @Binding var draggedID: String?
    @State private var isTargeted = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if rendersSnapshot {
            content
        } else {
            droppable(content)
        }
    }

    private func droppable(_ content: Content) -> some View {
        content
            .background {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.16))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -4)
                }
            }
            .contentShape(.rect)
            .onDrop(of: [.tallySessionOrder], delegate: SessionOrderDrop(
                model: model, target: target, draggedID: $draggedID, isTargeted: $isTargeted
            ))
    }
}

private struct SessionOrderDrop: DropDelegate {
    let model: AppModel
    let target: LiveSession
    @Binding var draggedID: String?
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        draggedID.map { model.canDropSession($0, onto: target) } ?? false
    }

    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropExited(info: DropInfo) { isTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard let id = draggedID else { return false }
        draggedID = nil
        return model.dropSession(id, onto: target)
    }
}

private struct TodaySection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var selected: String?
    @State private var hoverDate: Date?
    @State var expanded: Bool

    /// Validated categorical slots in fixed order (blue, orange, aqua, yellow,
    /// magenta, green, violet), stepped per mode; "Other" is neutral.
    private var palette: [Color] {
        colorScheme == .dark
            ? [0x3987e5, 0xd95926, 0x199e70, 0xc98500, 0xd55181, 0x008300, 0x9085e9].map { Color(hex: $0) }
            : [0x2a78d6, 0xeb6834, 0x1baf7a, 0xeda100, 0xe87ba4, 0x008300, 0x6250d6].map { Color(hex: $0) }
    }

    private func color(for series: String, in all: [ProjectUsage]) -> Color {
        if series == AppModel.otherSeries { return .gray }
        let index = all.firstIndex { $0.path == series } ?? 0
        return palette[min(index, palette.count - 1)]
    }

    var body: some View {
        let week = model.weekByProject
        let today: TokenTotals = selected.map { s in
            model.todayByProject.first { $0.path == s }?.totals ?? TokenTotals()
        } ?? model.totals(onDay: .now)

        SectionCard("Usage") {
            if let selected {
                Button("Show all") { withAnimation(.smooth) { self.selected = nil } }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Stop filtering by \(Project.name(of: selected))")
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(selected.map { "\(seriesName($0)) today" } ?? "Today")
                        Spacer()
                        Text("\(Format.cost(today.cost)) at API prices")
                            .monospacedDigit()
                            .help(model.billedPerToken
                                  ? "Today's tokens at Anthropic API prices."
                                  : "What today's tokens would cost on the Anthropic API. Your plan isn't billed per token.")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Stat(value: Format.tokens(today.total), label: "tokens")
                        Stat(value: Format.tokens(today.output), label: "output")
                        Stat(value: Format.tokens(today.cacheRead), label: "cache read")
                        Stat(value: "\(today.messages)", label: "replies")
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        withAnimation(.smooth(duration: 0.2)) { expanded.toggle() }
                    } label: {
                        Label("Weekly breakdown", systemImage: expanded ? "chevron.down" : "chevron.right")
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")

                    if expanded {
                        VStack(alignment: .leading, spacing: 10) {
                            chart(week)
                            if !week.series.isEmpty {
                                VStack(spacing: 2) {
                                    ForEach(week.series) { p in
                                        legendRow(p, color: color(for: p.path, in: week.series))
                                    }
                                }
                                Text(model.billedPerToken
                                     ? "Costs are estimated at Anthropic API prices."
                                     : "Costs are what the same usage would cost at Anthropic API prices. Your plan isn't billed per token.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .onChange(of: expanded) {
                    if !expanded { selected = nil; hoverDate = nil }
                }
            }
        }
    }

    private func seriesName(_ series: String) -> String {
        series == AppModel.otherSeries ? "Other" : Project.name(of: series)
    }

    private func chart(_ week: (series: [ProjectUsage], days: [ProjectDay])) -> some View {
        let domain = week.series.map(\.path)
        let range = week.series.map { color(for: $0.path, in: week.series) }
        let hovered = hoverDate.map { Calendar.current.startOfDay(for: $0) }

        return Chart {
            ForEach(week.days) { d in
                BarMark(
                    x: .value("Day", d.date, unit: .day),
                    yStart: .value("Tokens", d.start),
                    yEnd: .value("Tokens", d.start + d.tokens)
                )
                .foregroundStyle(by: .value("Project", d.series))
                .opacity(selected == nil || selected == d.series ? 1 : 0.2)
            }
            if let hovered {
                RuleMark(x: .value("Day", hovered, unit: .day))
                    .foregroundStyle(.secondary.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 18))
                    .zIndex(-1)
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        tooltip(for: hovered, in: week)
                    }
            }
        }
        .chartForegroundStyleScale(domain: domain, range: range)
        .chartLegend(.hidden)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            }
        }
        .chartXSelection(value: $hoverDate)
        .frame(height: 76)
        .accessibilityLabel("Tokens per day by project, last seven days")
    }

    private func tooltip(for date: Date, in week: (series: [ProjectUsage], days: [ProjectDay])) -> some View {
        let segments = week.days.filter { $0.date == date }.sorted { $0.tokens > $1.tokens }
        let total = segments.reduce(0) { $0 + $1.tokens }
        let cost = segments.reduce(0) { $0 + $1.cost }
        return VStack(alignment: .leading, spacing: 3) {
            Text(date.formatted(.dateTime.weekday(.wide).month().day()))
                .font(.caption.weight(.semibold))
            Text("\(Format.tokens(total)) tokens · \(Format.cost(cost))").font(.caption).foregroundStyle(.secondary)
            ForEach(segments) { s in
                HStack(spacing: 5) {
                    Circle().fill(color(for: s.series, in: week.series)).frame(width: 6, height: 6)
                    Text(seriesName(s.series)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Format.cost(s.cost)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        .padding(8)
        .frame(width: 190)
        .glassEffect(.regular, in: .rect(cornerRadius: 10))
    }

    private func legendRow(_ p: ProjectUsage, color: Color) -> some View {
        let isSelected = selected == p.path
        let isOther = p.path == AppModel.otherSeries
        return Button {
            withAnimation(.smooth) { selected = isSelected ? nil : p.path }
        } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
                Text(seriesName(p.path)).lineLimit(1)
                Spacer()
                Text("\(Format.tokens(p.totals.total)) · \(Format.cost(p.totals.cost)) this week")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(isSelected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isOther)
        .help(isOther ? "" : isSelected ? "Show all projects" : "Show only \(seriesName(p.path))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

private struct Stat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
