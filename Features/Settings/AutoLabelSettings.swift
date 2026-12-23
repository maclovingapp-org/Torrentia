import SwiftUI
import TorrentiaDomain

/// Rules that label new torrents automatically; the first rule that matches wins.
struct AutoLabelRulesGroup: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        SettingsGroup(title: String(localized: "Automatic labels"),
                      footer: String(localized: "The first rule that matches labels a new torrent, unless you or an RSS rule already chose a label. A folder remembered for that label becomes the destination.")) {
            if app.settings.autoLabelRules.isEmpty {
                SettingsNote(text: String(localized: "No rules yet."))
            }
            ForEach($app.settings.autoLabelRules) { $rule in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        OptionSwitch(title: String(localized: "Use this rule"), isOn: $rule.isEnabled)
                        Text(String(localized: "Label as")).font(Pulse.body).foregroundStyle(Pulse.text2)
                        PulsePicker(title: String(localized: "Label"), selection: $rule.labelID,
                                    options: app.settings.labels.map { (value: $0.id, title: $0.name) }, width: 200)
                        Spacer(minLength: 8)
                        Button {
                            app.settings.autoLabelRules.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(Pulse.text3)
                        }
                        .buttonStyle(.plain)
                        .pulseHelp(String(localized: "Delete rule"))
                        .accessibilityLabel(Text("Delete rule"))
                    }
                    HStack(spacing: 8) {
                        Text(String(localized: "when")).font(Pulse.body).foregroundStyle(Pulse.text2)
                        PulsePicker(title: String(localized: "Field"), selection: $rule.field,
                                    options: AutoLabelRule.Field.allCases.map { (value: $0, title: $0.title) }, width: 160)
                        if rule.field != .fileExtension {
                            PulsePicker(title: String(localized: "Match"), selection: $rule.match,
                                        options: AutoLabelRule.Match.allCases.map { (value: $0, title: $0.title) }, width: 160)
                        } else {
                            Text(String(localized: "is")).font(Pulse.body).foregroundStyle(Pulse.text2)
                        }
                        SettingsField(prompt: rule.field == .fileExtension ? "mkv" : String(localized: "Text"), text: $rule.value,
                                      monospaced: rule.match == .regex || rule.field == .fileExtension)
                    }
                }
                .padding(.vertical, 6)
            }
            Button(String(localized: "Add Rule")) {
                guard let label = app.settings.labels.first else { return }
                app.settings.autoLabelRules.append(AutoLabelRule(labelID: label.id))
            }
            .buttonStyle(.settingsCompact)
            .disabled(app.settings.labels.isEmpty)
            .accessibilityIdentifier("settings.autoLabel.add")
        }
    }
}
