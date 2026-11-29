import Foundation

/// Usage limits per project. When a limit is reached, Tally stops Claude
/// Code there through a hook (PreToolUse and UserPromptSubmit): the next
/// tool call or prompt in that project is refused with the reason, until
/// the limit's period resets or you resume it.
@MainActor
@Observable
final class Budgets {
    private(set) var rules: [BudgetRule] = []
    private(set) var statuses: [BudgetStatus] = []
    private(set) var hookError: String?

    @ObservationIgnored private var stoppedIDs: Set<String> = []

    private static let key = "budgetRules"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([BudgetRule].self, from: data) {
            rules = saved
        }
        // Keep the hook in step with the saved limits (e.g. after an update).
        if !CommandLine.arguments.contains("--render-menu"), !Demo.isOn { syncHook() }
    }

    var usesPlan: Bool { rules.contains { $0.enabled && ($0.sessionPercent != nil || $0.weeklyPercent != nil) } }
    var stopped: [BudgetStatus] { statuses.filter { $0.stoppedBecause != nil } }

    func save(_ rule: BudgetRule) {
        if let i = rules.firstIndex(where: { $0.id == rule.id }) { rules[i] = rule } else { rules.append(rule) }
        persist()
    }

    func delete(id: String) {
        rules.removeAll { $0.id == id }
        persist()
    }

    /// Lets a stopped project run until the end of the limit's period.
    func resume(id: String, model: AppModel) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[i].resumedUntil = periodEnd(of: rules[i], model: model)
        persist()
        evaluate(model)
    }

    /// Sample limits for `--demo`: shown, never saved or enforced.
    func loadDemo(_ demoRules: [BudgetRule], model: AppModel) {
        rules = demoRules
        evaluate(model)
    }

    private func persist() {
        guard !Demo.isOn else { return }
        if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data, forKey: Self.key) }
        syncHook()
    }

    private func syncHook() {
        do {
            try LimitHook.setInstalled(rules.contains { $0.enabled && !$0.isEmpty })
            hookError = nil
        } catch {
            hookError = "Couldn't update ~/.claude/settings.json: \(error.localizedDescription)"
        }
    }

    // MARK: Evaluating

    func evaluate(_ model: AppModel) {
        let plan: [String: PlanLimit] = {
            guard case .loaded(let limits) = model.plan else { return [:] }
            return Dictionary(uniqueKeysWithValues: limits.map { ($0.id, $0) })
        }()
        var result: [BudgetStatus] = []
        for i in rules.indices {
            // A resume lasts until its period ends.
            if let until = rules[i].resumedUntil, until < .now { rules[i].resumedUntil = nil }
            let rule = rules[i]
            let today = cost(rule.project, since: Calendar.current.startOfDay(for: .now), model: model)
            let week = cost(rule.project, since: Self.weekStart, model: model)
            var progress: [String] = []
            var reasons: [String] = []
            if let limit = rule.dailyCost {
                progress.append("\(Format.cost(today)) of \(Format.cost(limit)) today")
                if today >= limit { reasons.append("spent \(Format.cost(today)) today (limit \(Format.cost(limit)))") }
            }
            if let limit = rule.weeklyCost {
                progress.append("\(Format.cost(week)) of \(Format.cost(limit)) this week")
                if week >= limit { reasons.append("spent \(Format.cost(week)) this week (limit \(Format.cost(limit)))") }
            }
            if let limit = rule.sessionPercent, let p = plan["five_hour"]?.percent {
                progress.append("\(Int(p))% of \(Int(limit))% 5-hour")
                if p >= limit { reasons.append("5-hour plan usage is at \(Int(p))% (limit \(Int(limit))%)") }
            }
            if let limit = rule.weeklyPercent, let p = plan["seven_day"]?.percent {
                progress.append("\(Int(p))% of \(Int(limit))% weekly")
                if p >= limit { reasons.append("weekly plan usage is at \(Int(p))% (limit \(Int(limit))%)") }
            }
            let active = rule.enabled && rule.resumedUntil == nil && !reasons.isEmpty
            var status = BudgetStatus(rule: rule, projectName: Self.name(rule.project),
                                      stoppedBecause: active ? reasons.joined(separator: "; ") : nil,
                                      progress: progress.joined(separator: " · "))
            if rule.resumedUntil != nil, !reasons.isEmpty {
                status.progress += " · resumed until \(rule.resumedUntil!.formatted(date: .omitted, time: .shortened))"
            }
            result.append(status)
        }
        statuses = result

        let nowStopped = Set(stopped.map(\.id))
        guard !Demo.isOn else { return }
        for status in stopped where !stoppedIDs.contains(status.id) {
            Notifier.shared.budgetStopped(status)
        }
        stoppedIDs = nowStopped
        writeBlockList(model)
    }

    /// The hook's list: folders, plus transcripts of sessions Tally credits
    /// to a stopped project even though they run elsewhere (e.g. in ~).
    private func writeBlockList(_ model: AppModel) {
        var lines: [String] = []
        for status in stopped {
            let reason = "Tally stopped \(status.projectName): \(status.stoppedBecause ?? "limit reached"). Resume it in Tally to continue."
                .replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            if status.rule.project == BudgetRule.allProjects {
                lines.append("dir\t/\t\(reason)")
                continue
            }
            lines.append("dir\t\(status.rule.project)\t\(reason)")
            for session in model.sessions where Project.root(of: session.projectPath) == status.rule.project {
                if let url = session.transcriptURL { lines.append("transcript\t\(url.path)\t\(reason)") }
            }
        }
        LimitHook.writeBlockList(lines)
    }

    private func cost(_ project: String, since start: Date, model: AppModel) -> Double {
        var total = 0.0
        var day = start
        let cal = Calendar.current
        while day <= .now {
            for (key, totals) in model.days[model.dayKeyString(day)] ?? [:] {
                if project == BudgetRule.allProjects || Project.root(of: key) == project { total += totals.cost }
            }
            day = cal.date(byAdding: .day, value: 1, to: day)!
        }
        return total
    }

    private func periodEnd(of rule: BudgetRule, model: AppModel) -> Date {
        let cal = Calendar.current
        var ends: [Date] = []
        if rule.dailyCost != nil { ends.append(cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now))!) }
        if rule.weeklyCost != nil { ends.append(cal.date(byAdding: .day, value: 7, to: Self.weekStart)!) }
        if case .loaded(let limits) = model.plan {
            if rule.sessionPercent != nil, let r = limits.first(where: { $0.id == "five_hour" })?.resetsAt { ends.append(r) }
            if rule.weeklyPercent != nil, let r = limits.first(where: { $0.id == "seven_day" })?.resetsAt { ends.append(r) }
        }
        // Resume until the latest of the triggered periods ends.
        return ends.max() ?? cal.date(byAdding: .hour, value: 1, to: .now)!
    }

    static var weekStart: Date {
        Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? Calendar.current.startOfDay(for: .now)
    }

    static func name(_ project: String) -> String {
        project == BudgetRule.allProjects ? "All projects" : Project.name(of: project)
    }
}

/// Installs the hook that enforces limits, and the list it reads.
enum LimitHook {
    private static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Tally", directoryHint: .isDirectory)
    static let scriptURL = dir.appending(path: "limit-hook.sh")
    static let listURL = dir.appending(path: "blocked.tsv")
    private static var command: String { "/bin/sh '\(scriptURL.path)'" }

    /// Reads the hook's JSON with plutil (always on macOS), and exits 2 with
    /// the reason when the session's folder or transcript is on the list.
    private static let script = #"""
    #!/bin/sh
    # Tally usage limits. Exit 2 blocks the tool call or prompt and shows the reason.
    list="$HOME/Library/Application Support/Tally/blocked.tsv"
    [ -s "$list" ] || exit 0
    input=$(cat)
    cwd=$(printf '%s' "$input" | /usr/bin/plutil -extract cwd raw -o - - 2>/dev/null)
    transcript=$(printf '%s' "$input" | /usr/bin/plutil -extract transcript_path raw -o - - 2>/dev/null)
    tab=$(printf '\t')
    while IFS="$tab" read -r kind key reason; do
      case "$kind" in
        dir)
          if [ "$key" = "/" ]; then echo "$reason" >&2; exit 2; fi
          case "$cwd/" in "$key"/*) echo "$reason" >&2; exit 2 ;; esac ;;
        transcript)
          if [ -n "$transcript" ] && [ "$transcript" = "$key" ]; then echo "$reason" >&2; exit 2; fi ;;
      esac
    done < "$list"
    exit 0
    """#

    static func writeBlockList(_ lines: [String]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        // Skip the write when nothing changed; the hook reads it on every tool call.
        if (try? String(contentsOf: listURL, encoding: .utf8)) == text { return }
        try? text.write(to: listURL, atomically: true, encoding: .utf8)
    }

    static func setInstalled(_ install: Bool) throws {
        if install {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        }
        try ClaudeSettings.update { hooks in
            for event in ["PreToolUse", "UserPromptSubmit"] {
                var entries = (hooks[event] as? [[String: Any]] ?? []).filter { !isOurs($0) }
                if install {
                    var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5]]]
                    if event == "PreToolUse" { entry["matcher"] = "*" }
                    entries.append(entry)
                }
                hooks[event] = entries.isEmpty ? nil : entries
            }
        }
        if !install { writeBlockList([]) }
    }

    private static func isOurs(_ entry: [String: Any]) -> Bool {
        (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains("Tally/limit-hook.sh") == true }
    }
}
