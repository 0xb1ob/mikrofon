import SwiftUI

struct DeliverySettings: View {
    @ObservedObject var app: Dictation
    @State private var installation = Clipdeck.Installation.missing

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Insert at the cursor", systemImage: "text.cursor").fontWeight(.medium)
                Spacer()
                if app.canPaste {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Enable Accessibility") { app.allowPaste() }
                }
            }
            Hint("Mikrofon inserts into the original field if it’s still focused. Your Mac’s clipboard stays unchanged.")
        }.surface()

        VStack(alignment: .leading, spacing: 9) {
            Toggle("Save to Clipdeck", isOn: $app.settings.useClipdeck).toggleStyle(.switch).fontWeight(.medium)
            Hint("Save every finished dictation to the Microphone pinboard. Pins stay in Clipdeck until you remove them.")
            Divider()
            HStack {
                Hint(installation.status)
                Spacer()
                if case .found = installation {
                    Button("Open Microphone") { Clipdeck.openBoard() }
                } else { Button("Check again") { installation = Clipdeck.discover() } }
            }
        }
        .surface()
        .disabled(app.phase.busy)
        .onAppear { installation = Clipdeck.discover() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            installation = Clipdeck.discover()
        }

        VStack(alignment: .leading, spacing: 8) {
            Label("When the field changes", systemImage: "arrow.turn.down.right").fontWeight(.medium)
            if app.settings.useClipdeck {
                Hint("Find the result under Open Microphone in Clipdeck in the menu bar. Mikrofon keeps no history. Pausing Clipdeck or excluding Mikrofon stops new pins.")
                if let result = app.lastPin { Hint(result.label) }
            } else {
                Hint("Mikrofon shows unsent text once so you can select it. The text is discarded when you close that window.")
            }
        }.surface()
    }
}
