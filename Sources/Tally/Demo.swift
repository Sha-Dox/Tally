import Foundation

/// `--demo`: made-up sessions, projects and usage instead of yours, for
/// README screenshots. Nothing is read from Claude Code and nothing is saved.
enum Demo {
    static let isOn = CommandLine.arguments.contains("--demo")

    private static func project(_ name: String) -> String { NSHomeDirectory() + "/" + name }

    @MainActor
    static func load(into model: AppModel) {
        let now = Date.now
        func session(_ n: Int, _ title: String, _ folder: String, _ status: String, _ tokens: Int,
                     _ modelID: String, minutesAgo: Double, waitingFor: String? = nil) -> LiveSession {
            var s = LiveSession(id: "demo-\(n)", pid: Int32(90_000 + n), name: title, status: status,
                                startedAt: now.addingTimeInterval(-minutesAgo * 60),
                                launchCwd: project(folder), projectPath: project(folder))
            s.context = ContextReading(tokens: tokens, model: modelID, at: now, compacted: false)
            s.rexBlock = "demo"
            s.waitingFor = waitingFor
            return s
        }
        model.sessions = [
            session(1, "Add token refresh to the API client", "atlas-api", "busy", 182_000, "claude-opus-5-5", minutesAgo: 48),
            session(2, "Fix the flaky checkout test", "storefront", "waiting", 96_000, "claude-sonnet-5-5",
                    minutesAgo: 22, waitingFor: "Bash: npm test -- checkout"),
            session(3, "Move charts to Swift Charts", "pocket-ledger", "idle", 455_000, "claude-opus-5-5", minutesAgo: 130),
            session(4, "Profile slow report queries", "atlas-api", "busy", 612_000, "claude-fable-5-1", minutesAgo: 75),
            session(5, "Write the 2.0 release notes", "docs-site", "idle", 38_000, "claude-haiku-5-5", minutesAgo: 9),
        ]
        // `--demo --no-limits`: as if on an API key.
        if CommandLine.arguments.contains("--no-limits") {
            model.plan = .noLimits(.perToken("an API key"))
        } else { model.plan = .loaded([
            PlanLimit(id: "five_hour", title: "Current session", percent: 42, resetsAt: now.addingTimeInterval(2 * 3600 + 13 * 60)),
            PlanLimit(id: "seven_day", title: "Weekly · all models", percent: 18, resetsAt: now.addingTimeInterval(4 * 86400 + 5 * 3600)),
        ]) }

        // A week of usage: (project, tokens in millions per day, oldest first).
        let usage: [(String, [Double])] = [
            ("atlas-api", [38, 52, 61, 44, 70, 66, 58]),
            ("storefront", [22, 18, 30, 41, 26, 35, 29]),
            ("pocket-ledger", [30, 44, 12, 0, 18, 39, 47]),
            ("docs-site", [6, 9, 4, 12, 8, 5, 14]),
            ("infra", [0, 14, 21, 9, 0, 11, 6]),
            ("ml-notebooks", [11, 0, 7, 16, 13, 0, 9]),
            ("cli-tools", [4, 7, 3, 5, 9, 6, 8]),
            ("dotfiles", [2, 1, 3, 0, 2, 4, 1]),
            ("scratch", [1, 3, 0, 2, 1, 2, 3]),
        ]
        let cal = Calendar.current
        var days: [String: [String: TokenTotals]] = [:]
        for offset in 0..<7 {
            let date = cal.date(byAdding: .day, value: offset - 6, to: now)!
            var day: [String: TokenTotals] = [:]
            for (name, perDay) in usage where perDay[offset] > 0 {
                let total = Int(perDay[offset] * 1_000_000)
                var t = TokenTotals()
                t.cacheRead = total * 90 / 100
                t.cacheWrite = total * 6 / 100
                t.input = total * 1 / 100
                t.output = total - t.cacheRead - t.cacheWrite - t.input
                t.messages = total / 90_000
                // Roughly Opus prices: cache reads dominate.
                t.cost = Double(t.cacheRead) * 0.2e-6 + Double(t.cacheWrite) * 8e-6
                    + Double(t.input) * 4e-6 + Double(t.output) * 20e-6
                day[project(name)] = t
            }
            days[model.dayKeyString(date)] = day
        }
        model.days = days
        model.lastUpdated = now
        model.budgets.loadDemo([
            BudgetRule(project: project("storefront"), dailyCost: 25),
            BudgetRule(project: BudgetRule.allProjects, weeklyPercent: 80),
        ], model: model)
    }
}

