import SwiftUI

struct PanelPreferences: DynamicProperty {
    @AppStorage("panelHeight") var height = PanelHeight.standard
    @AppStorage("panelSessionRows") var sessionRows = 3
    @AppStorage("panelUsage") var usage = PanelUsage.summary
    @AppStorage("panelContextBanner") var contextBanner = true
}

enum PanelHeight: Int, CaseIterable, Identifiable {
    case compact = 480, standard = 640, tall = 800
    var id: Self { self }
    var title: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .tall: "Tall"
        }
    }
}

enum PanelUsage: String, CaseIterable, Identifiable {
    case hidden, summary, detailed
    var id: Self { self }
    var title: String {
        switch self {
        case .hidden: "Hidden"
        case .summary: "Summary"
        case .detailed: "Expanded"
        }
    }
}

struct PanelSettings: View {
    @AppStorage(SettingsKey.showPlan) private var showPlan = true
    private var panel = PanelPreferences()

    var body: some View {
        Section {
            Picker("Maximum height", selection: panel.$height) {
                ForEach(PanelHeight.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Sessions shown at first", selection: panel.$sessionRows) {
                Text("Hidden").tag(0)
                ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
            }
        } header: {
            Text("Layout")
        } footer: {
            Text("The panel scrolls when it reaches its height limit. Show more opens the rest of your sessions.")
        }

        Section("Contents") {
            Toggle("Plan limits", isOn: $showPlan)
            Toggle("Context warning banner", isOn: panel.$contextBanner)
            Picker("Usage", selection: panel.$usage) {
                ForEach(PanelUsage.allCases) { Text($0.title).tag($0) }
            }
        }

        Section {
            Button("Restore Panel Defaults") {
                panel.height = .standard
                panel.sessionRows = 3
                panel.usage = .summary
                panel.contextBanner = true
                showPlan = true
            }
        }
    }
}
