import AppKit
import SwiftUI

/// A floating Liquid Glass panel for updates, styled like Tally's menu.
@MainActor
final class UpdateWindow: NSObject, NSWindowDelegate {
    private let updates: Updates
    private var window: NSWindow?

    init(updates: Updates) { self.updates = updates }

    func show() {
        if window == nil {
            let window = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                                    styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.delegate = self
            let host = NSHostingController(rootView: UpdateView(updates: updates).padding(24))
            // The window follows the content's size as the update moves along.
            host.sizingOptions = .preferredContentSize
            window.contentViewController = host
            window.layoutIfNeeded()
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let window, window.isVisible else { return }
        window.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        updates.windowClosed()
    }
}

/// Borderless, but still takes key focus so Return and Escape work.
private final class GlassPanel: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

struct UpdateView: View {
    let updates: Updates

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .leading, spacing: 18) {
                header
                content
                buttons
            }
            .padding(22)
            .frame(width: 440, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
        }
        .animation(.smooth, value: updates.phase)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 60, height: 60)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .contentTransition(.opacity)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var title: String {
        let version = updates.release?.version ?? ""
        switch updates.phase {
        case .idle, .available: return updates.readyOnQuit != nil ? "Tally \(version) is ready" : "Tally \(version) is here"
        case .checking: return "Checking for updates…"
        case .downloading: return "Downloading Tally \(version)"
        case .extracting: return "Getting it ready…"
        case .readyToInstall: return "Tally \(version) is ready"
        case .installing: return "Installing…"
        case .upToDate: return "You're up to date"
        case .failed: return "Couldn't update"
        }
    }

    private var subtitle: String {
        switch updates.phase {
        case .upToDate: return "Tally \(updates.currentVersion) is the latest version."
        case .installing: return "Tally will reopen in a moment."
        case .failed: return "Try again later, or download it from GitHub."
        case .checking: return "You have Tally \(updates.currentVersion)."
        default:
            var parts = ["You have \(updates.currentVersion)"]
            if let date = updates.release?.date { parts.append("released \(date.formatted(.relative(presentation: .named)))") }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        switch updates.phase {
        case .idle, .available, .readyToInstall:
            if let notes = updates.release?.notes, !notes.isEmpty {
                ScrollView {
                    ReleaseNotes(markdown: notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .background(.fill.quinary, in: .rect(cornerRadius: 16))
                .scrollIndicators(.automatic)
            }
        case .downloading(let received, let expected):
            progress(expected.map { Double(received) / Double(max($0, 1)) },
                     label: expected.map { "\(bytes(received)) of \(bytes($0))" } ?? bytes(received))
        case .extracting(let fraction):
            progress(fraction, label: "Unpacking")
        case .checking, .installing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(updates.phase == .checking ? "Looking for a newer version…" : "Replacing the app and relaunching…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        case .upToDate:
            EmptyView()
        case .failed(let message):
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: .rect(cornerRadius: 14))
        }
    }

    private func progress(_ fraction: Double?, label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fraction {
                MeterBar(fraction: fraction, tint: .orange)
            } else {
                ProgressView().progressViewStyle(.linear).tint(.orange)
            }
            HStack {
                Text(label)
                Spacer()
                if let fraction { Text(fraction, format: .percent.precision(.fractionLength(0))) }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func bytes(_ n: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 10) {
            switch updates.phase {
            case .idle, .available:
                if updates.readyOnQuit == nil, updates.release?.critical == false {
                    Button("Skip This Version") { updates.skip() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Later") { updates.later() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button(updates.release?.downloaded == true ? "Restart to Update" : "Update Now") { updates.install() }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .keyboardShortcut(.defaultAction)
            case .readyToInstall:
                Spacer()
                Button("Later") { updates.later() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Restart Tally") { updates.install() }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .keyboardShortcut(.defaultAction)
            case .checking, .downloading, .extracting:
                Spacer()
                Button("Cancel") { updates.later() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            case .installing:
                EmptyView()
            case .upToDate, .failed:
                if case .failed = updates.phase {
                    SwiftUI.Link("Releases on GitHub", destination: URL(string: "https://github.com/Sha-Dox/Tally/releases")!)
                        .font(.callout)
                }
                Spacer()
                Button("OK") { updates.later() }
                    .buttonStyle(.glassProminent)
                    .tint(.orange)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
    }
}

/// The release notes: Markdown headings, bullets and inline styles.
private struct ReleaseNotes: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text):
                    Text(inline(text))
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(.orange).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                        Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case .text(let text):
                    Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private enum Block { case heading(String), bullet(String), text(String) }

    private var blocks: [Block] {
        var result: [Block] = []
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") { continue }
            if line.hasPrefix("#") {
                result.append(.heading(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                result.append(.bullet(String(line.dropFirst(2))))
            } else if !raw.hasPrefix(" "), case .bullet = result.last {
                result.append(.text(line))
            } else if case .bullet(let previous) = result.last, raw.hasPrefix(" ") {
                result[result.count - 1] = .bullet(previous + " " + line)
            } else {
                result.append(.text(line))
            }
        }
        return result
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// In the menu when an update is waiting: one click to see it or restart into it.
struct UpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updates = model.updates
        if updates.hasPendingUpdate, let release = updates.release {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .symbolEffect(.bounce, options: .repeat(2))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tally \(release.version) is \(updates.readyOnQuit != nil ? "ready" : "available")")
                        .font(.callout.weight(.semibold))
                    Text(updates.readyOnQuit != nil ? "Installs when Tally quits, or restart now." : "See what's new.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(updates.readyOnQuit != nil ? "Restart" : "Update") {
                    if updates.readyOnQuit != nil { updates.install() } else { updates.showWindow() }
                }
                .buttonStyle(.glassProminent)
                .tint(.orange)
                .controlSize(.small)
            }
            .padding(12)
            .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 16))
        }
    }
}

/// Settings → General → Updates.
struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updates = model.updates
        Section {
            Toggle("Check for updates automatically", isOn: $updates.automaticallyChecks)
            Toggle("Download and install automatically", isOn: $updates.automaticallyDownloads)
                .disabled(!updates.automaticallyChecks)
            LabeledContent {
                Button("Check Now") { updates.checkNow() }
                    .disabled(!updates.canCheck)
            } label: {
                Text("Tally \(updates.currentVersion)")
                if let date = updates.lastChecked {
                    Text("Last checked \(date.formatted(.relative(presentation: .named)))")
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Automatic updates download in the background and install the next time Tally quits. Updates are signed and checked before they install.")
                .foregroundStyle(.secondary)
        }
    }
}
