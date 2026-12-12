import Foundation
import os

/// A running interactive Claude Code session, from ~/.claude/sessions/<pid>.json
/// enriched with what its transcript says.
struct LiveSession: Identifiable, Hashable {
    let id: String
    let pid: Int32
    var name: String
    var status: String
    var startedAt: Date
    var launchCwd: String
    var projectPath: String
    var transcriptURL: URL?
    var context: ContextReading?
    var rexBlock: String?
    /// What a "waiting" session needs from the user, e.g. a permission prompt.
    var waitingFor: String?

    /// Whether the session has worked inside a project folder at all.
    var hasProject: Bool { Project.isProject(Project.root(of: projectPath)) }
    /// The project's folder name, or the session's title when it has none.
    var projectName: String { hasProject ? Project.name(of: Project.root(of: projectPath)) : name }

    var isBusy: Bool { status == "busy" }
    var isIdle: Bool { status == "idle" }
    var isWaiting: Bool { status == "waiting" }
    /// Mid-turn: working, or stopped at a prompt that needs you.
    var isActive: Bool { isBusy || isWaiting }
    var canControl: Bool { rexBlock != nil }
}

/// The context size of a session, taken from the usage of its latest main-chain reply.
struct ContextReading: Hashable {
    var tokens: Int?
    var model: String?
    var at: Date?
    var compacted: Bool
}

struct TokenTotals: Codable, Hashable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var messages = 0
    /// What these tokens would cost at Anthropic API prices, in US dollars.
    var cost = 0.0

    var total: Int { input + output + cacheRead + cacheWrite }

    mutating func add(_ other: TokenTotals) {
        input += other.input
        output += other.output
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        messages += other.messages
        cost += other.cost
    }
}

/// Anthropic API list prices in dollars per million tokens, used to show what
/// usage would cost on the API. Cache writes are 1.25x input for the 5-minute
/// lifetime and 2x for the 1-hour one (Claude Code's).
struct APIPrice {
    let input: Double
    let output: Double
    let cacheRead: Double

    /// Longest matching model id prefix wins; nil for models not listed.
    static func forModel(_ id: String, promptTokens: Int) -> APIPrice? {
        let table: [(String, APIPrice)] = [
            ("claude-fable-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
            ("claude-mythos-5-1", .init(input: 10, output: 50, cacheRead: 0.25)),
            ("claude-fable-5", .init(input: 10, output: 50, cacheRead: 1)),
            ("claude-mythos-5", .init(input: 10, output: 50, cacheRead: 1)),
            ("claude-opus-5-5", .init(input: 4, output: 20, cacheRead: 0.20)),
            ("claude-opus-5", .init(input: 5, output: 25, cacheRead: 0.50)),
            ("claude-opus-4-8", .init(input: 5, output: 25, cacheRead: 0.50)),
            ("claude-opus-4-7", .init(input: 5, output: 25, cacheRead: 0.50)),
            ("claude-opus-4-6", .init(input: 5, output: 25, cacheRead: 0.50)),
            ("claude-sonnet-5-5", .init(input: 2, output: 10, cacheRead: 0.20)),
            ("claude-sonnet-5", .init(input: 2, output: 10, cacheRead: 0.20)),
            ("claude-sonnet-4-6", .init(input: 3, output: 15, cacheRead: 0.30)),
            ("claude-haiku-4-5", .init(input: 1, output: 5, cacheRead: 0.10)),
        ]
        if id.hasPrefix("claude-haiku-5-5") {
            // Priced higher once the prompt is over 100K tokens.
            return promptTokens > 100_000
                ? .init(input: 0.50, output: 2.50, cacheRead: 0.05)
                : .init(input: 0.10, output: 0.50, cacheRead: 0.01)
        }
        return table.filter { id.hasPrefix($0.0) }.max { $0.0.count < $1.0.count }?.1
    }
}

enum Project {
    /// Collapses a working directory to its project folder: the enclosing git
    /// repository, else the top-level folder under home (agents often cd into
    /// subfolders), or the path itself.
    static func root(of path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix("/private/tmp") || path.hasPrefix("/tmp") { return "/tmp" }
        guard path.hasPrefix(home + "/") else { return path.hasPrefix("-") ? home : path }
        if let repo = gitRoot(of: path, below: home) { return repo }
        let rest = path.dropFirst(home.count + 1)
        let first = rest.split(separator: "/").first.map(String.init) ?? ""
        return first.isEmpty ? home : home + "/" + first
    }

    /// Whether a project folder is real work rather than where sessions start
    /// (home), scratch space, or Claude Code's own files.
    static func isProject(_ root: String) -> Bool {
        let home = NSHomeDirectory()
        return root != home && root != "/tmp" && root.hasPrefix("/")
            && !root.hasPrefix(home + "/.claude") && !root.hasPrefix("/private/var/folders")
    }

    private static let gitRoots = OSAllocatedUnfairLock(initialState: [String: String?]())

    private static func gitRoot(of path: String, below home: String) -> String? {
        if let cached = gitRoots.withLock({ $0[path] }) { return cached }
        var dir = path
        var found: String?
        while dir.count > home.count {
            if FileManager.default.fileExists(atPath: dir + "/.git") { found = dir; break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        let result = found
        gitRoots.withLock { $0[path] = result }
        return result
    }

    static func name(of path: String) -> String {
        if path == NSHomeDirectory() { return "Home" }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }
}

struct ProjectUsage: Identifiable, Hashable {
    let path: String
    let totals: TokenTotals
    var id: String { path }
    var name: String { Project.name(of: path) }
}

/// One stacked bar segment: a project's tokens on one day.
struct ProjectDay: Identifiable, Hashable {
    let date: Date
    let series: String
    /// Tokens stacked below this segment on the same day.
    let start: Int
    let tokens: Int
    let cost: Double
    var id: String { "\(date.timeIntervalSince1970)|\(series)" }
}

struct PlanLimit: Identifiable, Hashable {
    let id: String
    let title: String
    let percent: Double
    let resetsAt: Date?
}

enum PlanState: Equatable {
    case loading
    case loaded([PlanLimit])
    /// No 5-hour or weekly limits to show, so Tally shows spend instead.
    case noLimits(NoLimits)
    case unavailable(String)
}

enum NoLimits: Equatable {
    /// Billed per token: an API key or a cloud provider, named here.
    case perToken(String)
    /// Signed in to a Claude plan that reports no usage limits.
    case unlimitedPlan
}

enum Format {
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        switch v {
        case 1_000_000_000...: return String(format: "%.1fB", v / 1_000_000_000)
        case 10_000_000...: return String(format: "%.0fM", v / 1_000_000)
        case 1_000_000...: return String(format: "%.1fM", v / 1_000_000)
        case 1_000...: return String(format: "%.0fK", v / 1_000)
        default: return "\(n)"
        }
    }

    static func cost(_ dollars: Double) -> String {
        dollars.formatted(.currency(code: "USD").precision(.fractionLength(dollars >= 100 ? 0 : 2)))
    }

    /// "claude-opus-5-5" → "Opus 5.5"
    static func model(_ id: String?) -> String? {
        guard var id, !id.isEmpty, id != "<synthetic>" else { return nil }
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        parts.removeAll { $0.count == 8 && Int($0) != nil }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().joined(separator: ".")
        return version.isEmpty ? family.capitalized : "\(family.capitalized) \(version)"
    }

    /// "0.4×", "1.2×", "12×"
    static func pace(_ multiple: Double) -> String {
        String(format: multiple >= 10 ? "%.0f×" : "%.1f×", multiple)
    }

    /// A time today, or a weekday and time further out.
    static func clock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func resets(_ date: Date?) -> String? {
        guard let date else { return nil }
        let interval = date.timeIntervalSinceNow
        if interval <= 0 { return "Resetting now" }
        if interval < 24 * 3600 {
            let f = DateComponentsFormatter()
            f.allowedUnits = interval < 3600 ? [.minute] : [.hour, .minute]
            f.unitsStyle = .abbreviated
            return "Resets in \(f.string(from: interval) ?? "")"
        }
        return "Resets \(date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
    }
}
