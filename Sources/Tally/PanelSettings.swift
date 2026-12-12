import SwiftUI

struct PanelPreferences: DynamicProperty {
    static let defaultHeight = PanelHeight.standard
    static let defaultSessionRows = 3
    static let defaultUsage = PanelUsage.summary

    @AppStorage(SettingsKey.panelHeight) var height = Self.defaultHeight
    @AppStorage(SettingsKey.panelSessionRows) var sessionRows = Self.defaultSessionRows
    @AppStorage(SettingsKey.panelUsage) var usage = Self.defaultUsage
    @AppStorage(SettingsKey.panelContextBanner) var contextBanner = true

    func restoreDefaults() {
        height = Self.defaultHeight
        sessionRows = Self.defaultSessionRows
        usage = Self.defaultUsage
        contextBanner = true
    }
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

        Section {
            Toggle("Plan limits", isOn: $showPlan)
            Toggle("Context warning banner", isOn: panel.$contextBanner)
            Picker("Usage", selection: panel.$usage) {
                ForEach(PanelUsage.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Contents")
        } footer: {
            Text("On an API key, Amazon Bedrock, Google Vertex AI or a plan without limits, Plan limits shows your spend at API prices instead.")
        }

        Section {
            Button("Restore Panel Defaults") {
                panel.restoreDefaults()
                showPlan = true
            }
        }
    }
}
