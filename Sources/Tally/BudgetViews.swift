import SwiftUI

/// Settings → Limits: per-project usage limits that stop Claude Code.
struct LimitsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let budgets = model.budgets
        Section {
            if budgets.rules.isEmpty {
                Text("No limits yet.").foregroundStyle(.secondary)
            }
            LabeledContent("Add a limit") {
                Menu("Add Limit") {
                    Button("All Projects") { add(BudgetRule.allProjects) }
                    Divider()
                    ForEach(model.budgetProjects.prefix(25), id: \.self) { path in
                        Button(Project.name(of: path)) { add(path) }
                    }
                }
                .fixedSize()
            }
        } header: {
            Text("Usage Limits")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("When a limit is reached, Tally stops Claude Code in that project: its next tool call or prompt is refused with the reason. It runs again when the period resets, or when you resume it. Costs are at API prices.")
                if let error = budgets.hookError { Text(error).foregroundStyle(.red) }
            }
            .foregroundStyle(.secondary)
        }

        ForEach(budgets.rules) { rule in
            RuleEditor(rule: rule, status: budgets.statuses.first { $0.id == rule.id })
        }
    }

    private func add(_ project: String) {
        model.budgets.save(BudgetRule(project: project, dailyCost: 10))
        model.budgets.evaluate(model)
    }
}

private struct RuleEditor: View {
    @Environment(AppModel.self) private var model
    let rule: BudgetRule
    let status: BudgetStatus?

    var body: some View {
        Section {
            Toggle("On", isOn: binding(\.enabled))
            // Plan limits only when there are some (or one is already set).
            if hasPlanLimits || current.sessionPercent != nil {
                LimitField(title: "5-hour plan usage", value: binding(\.sessionPercent), unit: .percent, suggested: 80)
            }
            if hasPlanLimits || current.weeklyPercent != nil {
                LimitField(title: "Weekly plan usage", value: binding(\.weeklyPercent), unit: .percent, suggested: 80)
            }
            LimitField(title: "Spend today", value: binding(\.dailyCost), unit: .dollars, suggested: 10)
            LimitField(title: "Spend this week", value: binding(\.weeklyCost), unit: .dollars, suggested: 50)
            if let status {
                LabeledContent {
                    if status.stoppedBecause != nil {
                        Button("Resume") { model.budgets.resume(id: rule.id, model: model) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if let reason = status.stoppedBecause {
                            Label("Stopped: \(reason)", systemImage: "stop.circle.fill").foregroundStyle(.red)
                        } else {
                            Label("Running", systemImage: "checkmark.circle").foregroundStyle(.green)
                        }
                        if !status.progress.isEmpty {
                            Text(status.progress).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text(Budgets.name(rule.project))
                Spacer()
                Button("Remove", role: .destructive) {
                    model.budgets.delete(id: rule.id)
                    model.budgets.evaluate(model)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    private var current: BudgetRule { model.budgets.rules.first { $0.id == rule.id } ?? rule }

    private var hasPlanLimits: Bool {
        if case .noLimits = model.plan { return false }
        return true
    }

    private func binding<T>(_ key: WritableKeyPath<BudgetRule, T>) -> Binding<T> {
        Binding(
            get: { (model.budgets.rules.first { $0.id == rule.id } ?? rule)[keyPath: key] },
            set: { value in
                var updated = model.budgets.rules.first { $0.id == rule.id } ?? rule
                updated[keyPath: key] = value
                // Changing a limit clears a resume, so the new limit applies now.
                updated.resumedUntil = nil
                model.budgets.save(updated)
                model.budgets.evaluate(model)
            }
        )
    }
}

/// A threshold that can be switched on with a value.
private struct LimitField: View {
    enum Unit { case percent, dollars }
    let title: String
    @Binding var value: Double?
    let unit: Unit
    let suggested: Double

    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? suggested : nil }))
            Spacer()
            if let current = value {
                HStack(spacing: 4) {
                    if unit == .dollars { Text("$").foregroundStyle(.secondary) }
                    TextField(title, value: Binding(get: { current }, set: { value = max(0, $0) }),
                              format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    if unit == .percent { Text("%").foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// Menu banner while a limit has stopped a project.
struct BudgetBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.budgets.stopped) { status in
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "stop.circle.fill").foregroundStyle(.red).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stopped \(status.projectName)").font(.callout.weight(.semibold))
                    Text(status.stoppedBecause ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("Resume") { model.budgets.resume(id: status.id, model: model) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .padding(12)
            .glassEffect(.regular.tint(.red.opacity(0.15)), in: .rect(cornerRadius: 16))
        }
    }
}
