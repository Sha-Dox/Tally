import Foundation


/// A usage limit: when any of its thresholds is reached, Tally stops Claude
/// Code in that project until the period resets or you resume it.
struct BudgetRule: Codable, Equatable, Identifiable, Sendable {
    var id: String
    /// A project folder, or `BudgetRule.allProjects`.
    var project: String
    var enabled: Bool
    /// Plan usage, in percent of the 5-hour and weekly limits.
    var sessionPercent: Double?
    var weeklyPercent: Double?
    /// The project's usage at API prices, in dollars.
    var dailyCost: Double?
    var weeklyCost: Double?
    /// Resumed by hand: ignore this rule until then.
    var resumedUntil: Date?

    static let allProjects = "*"

    init(id: String = UUID().uuidString, project: String, enabled: Bool = true,
                sessionPercent: Double? = nil, weeklyPercent: Double? = nil,
                dailyCost: Double? = nil, weeklyCost: Double? = nil, resumedUntil: Date? = nil) {
        self.id = id
        self.project = project
        self.enabled = enabled
        self.sessionPercent = sessionPercent
        self.weeklyPercent = weeklyPercent
        self.dailyCost = dailyCost
        self.weeklyCost = weeklyCost
        self.resumedUntil = resumedUntil
    }

    var isEmpty: Bool { sessionPercent == nil && weeklyPercent == nil && dailyCost == nil && weeklyCost == nil }
}

/// A rule with where it stands now.
struct BudgetStatus: Codable, Equatable, Identifiable, Sendable {
    var rule: BudgetRule
    var projectName: String
    /// Why it stopped the project, or nil while within its limits.
    var stoppedBecause: String?
    /// e.g. "$3.20 of $10 today · 41% of 5-hour"
    var progress: String
    var id: String { rule.id }

    init(rule: BudgetRule, projectName: String, stoppedBecause: String?, progress: String) {
        self.rule = rule
        self.projectName = projectName
        self.stoppedBecause = stoppedBecause
        self.progress = progress
    }
}
