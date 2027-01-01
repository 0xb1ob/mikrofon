import SwiftUI
import AppKit
import AVFoundation
import Carbon.HIToolbox

extension Color {
    static let coral = Color(red: 0.94, green: 0.325, blue: 0.24)
}

struct BrandMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.49, blue: 0.35), .coral],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            HStack(spacing: 2.5) {
                ForEach([8, 17, 24, 13, 7].indices, id: \.self) { i in
                    Capsule().fill(.white).frame(width: 3.3, height: CGFloat([8, 17, 24, 13, 7][i]))
                }
            }
        }.frame(width: 40, height: 40)
    }
}

struct SettingsView: View {
    @ObservedObject var app: Dictation
    @StateObject private var preview = CleanupPreview()
    @Environment(\.colorScheme) private var scheme

    // Use the running app's own release metadata.
    static let version = versionLabel(Bundle.main.infoDictionary ?? [:])

    static func versionLabel(_ info: [String: Any]) -> String {
        guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty
        else { return "Development" }
        guard let build = info["CFBundleVersion"] as? String, !build.isEmpty
        else { return "Version \(version)" }
        return "Version \(version) (\(build))"
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                Text(app.section.rawValue).font(.system(size: 23, weight: .semibold))
                switch app.section {
                case .general: general
                case .delivery: DeliverySettings(app: app)
                case .cleanup: cleanup
                case .dictionary: dictionary
                case .connection: ConnectionView(app: app)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.top, 31)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 684, height: 505)
        .tint(.coral)
        .onChange(of: app.section) { _, _ in
            if app.recordingShortcut { app.setRecordingShortcut(false) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                BrandMark()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mikrofon").font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(Self.version)
                        .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .accessibilityIdentifier("MikrofonVersion")
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.leading, 7).padding(.top, 40).padding(.bottom, 23)
            ForEach(SectionID.allCases) { page in
                let selected = app.section == page
                Button {
                    app.section = page
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: page.symbol).font(.system(size: 14, weight: .medium))
                            .frame(width: 20).foregroundStyle(selected ? .white : Color.secondary)
                        Text(page.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                        Spacer()
                    }
                    .padding(.horizontal, 10).frame(height: 34)
                    .foregroundStyle(selected ? .white : Color.primary)
                    .background(selected ? Color.coral : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            HStack(spacing: 7) {
                Circle().fill(app.phase.busy ? Color.coral : (app.permissionNeeded || !app.configured || app.needsCleanupKey ? .orange : .green))
                    .frame(width: 7, height: 7)
                Text(app.status).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
            }.padding(.leading, 10).padding(.bottom, 21)
        }
        .padding(.horizontal, 12).frame(width: 177)
        .background(scheme == .dark ? Color(white: 0.13) : Color(red: 0.935, green: 0.935, blue: 0.945))
    }

    @ViewBuilder private var general: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Dictation shortcut").fontWeight(.medium)
                Spacer()
                if app.settings.shortcut != Shortcut() {
                    Button("Reset") { app.setShortcut(Shortcut()) }.buttonStyle(.link)
                }
                Button(app.recordingShortcut ? "Press keys…" : app.settings.shortcut.title) {
                    app.setRecordingShortcut(!app.recordingShortcut)
                }
                .controlSize(.large)
                .disabled(app.phase.busy)
                .background {
                    if app.recordingShortcut { ShortcutRecorder(app: app).frame(width: 1, height: 1) }
                }
            }
            if app.recordingShortcut {
                Hint("Press a combination, function key, right ⌥ or right ⌘. Esc cancels.")
            } else if !app.shortcutIssue.isEmpty {
                Text(app.shortcutIssue).font(.caption).foregroundStyle(.orange)
            }
            Divider()
            Picker("Activation", selection: $app.settings.activation) {
                ForEach(Activation.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).disabled(app.phase.busy)
            Hint(app.settings.activation.help)
        }.surface()

        VStack(spacing: 12) {
            if app.micAccess == .authorized {
                MicrophonePicker(uid: $app.settings.microphoneUID)
                    .disabled(app.phase.busy)
            } else {
                accessRow("mic", "Microphone", "Listen while dictating", false,
                          app.micAccess == .notDetermined ? "Allow" : "Open Settings", app.allowMicrophone)
            }
            Divider()
            accessRow("cursorarrow.click.2", "Accessibility", "Insert into the original field without touching the clipboard",
                      app.canPaste, "Enable", app.allowPaste)
        }.surface()

        HStack {
            Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("Floating widget").fontWeight(.medium)
                Hint("Click to dictate. Drag to move. Right-click for options.")
            }
            Spacer()
            Button("Center") { app.resetWidget?() }.disabled(!app.settings.showWidget)
            Toggle("Show widget", isOn: $app.settings.showWidget).toggleStyle(.switch).labelsHidden()
        }.surface()
        if !app.detail.isEmpty { Hint(app.detail).lineLimit(2) }
    }

    private func accessRow(_ symbol: String, _ title: String, _ subtitle: String,
                           _ allowed: Bool, _ actionName: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Hint(subtitle)
            }
            Spacer()
            if allowed {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.system(size: 17))
                    .accessibilityLabel("Allowed")
            } else { Button(actionName, action: action) }
        }
    }

    @ViewBuilder private var cleanup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Cleanup", selection: $app.settings.cleanup) {
                ForEach(CleanupMode.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            Hint(app.settings.cleanup.help)
        }.surface()
        if app.settings.cleanup == .ai {
            CleanupSettings(app: app)
        } else {
            VStack(alignment: .leading, spacing: 11) {
                Text("What changes").fontWeight(.semibold)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "quote.opening").foregroundStyle(.secondary)
                    Text(CleanupPreview.sample).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "arrow.turn.down.right").foregroundStyle(Color.coral)
                    Text(preview.text(for: app.settings) ?? "Updating…")
                        .onChange(of: app.settings.dictionary as NSString, initial: true) { _, source in
                            preview.request(source)
                        }
                        .onDisappear { preview.cancel() }
                }
                Divider()
                Hint("Choose AI to fix grammar, interpret corrections and format longer messages using your instructions. It adds a network request.")
            }.surface()
        }
    }

    static func dictionaryRowCount(_ text: String) -> Int {
        // Match Character.isNewline without building substrings. Counting row
        // starts treats CRLF just like any other run of separators.
        var count = 0
        var atRowStart = true
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A...0x0D, 0x85, 0x2028, 0x2029:
                atRowStart = true
            default:
                if atRowStart { count += 1 }
                atRowStart = false
            }
        }
        return count
    }

    @ViewBuilder private var dictionary: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Context").fontWeight(.medium)
            Editor(text: $app.settings.connection.context).frame(height: 60)
                .accessibilityLabel("Dictation context")
                .onChange(of: app.settings.connection.context) { _, value in
                    if value.count > 800 { app.settings.connection.context = String(value.prefix(800)) }
                }
        }
        VStack(alignment: .leading, spacing: 8) {
            let rows = Self.dictionaryRowCount(app.settings.dictionary)
            HStack {
                Text("Custom words").fontWeight(.medium)
                Spacer()
                Text("\(rows) entries")
                    .font(.caption).foregroundStyle(.secondary)
            }
            CustomWordsEditor(text: $app.settings.dictionary, rows: rows).frame(height: 220)
                .accessibilityLabel("Custom words")
            Hint("One spelling per line. Use “git hub → GitHub” for a fixed replacement. The first 100 eligible spellings guide recognition. All replacements run locally.")
        }
    }
}

@MainActor
final class CleanupPreview: ObservableObject {
    nonisolated static let sample = "Um, can you, uh, check the logs?"

    struct Example {
        let off: String
        let instant: String

        init(_ source: String) {
            // Both modes use the same full matcher, including local-only aliases.
            let vocabulary = Vocabulary.compiled(source)
            off = vocabulary.apply(to: sample)
            instant = vocabulary.apply(to: TextProcessing.clean(sample))
        }
    }

    // Compare exact sources like the vocabulary cache, even for canonically
    // equivalent spellings. Keep the previous example hidden during an edit.
    @Published private var result: (source: NSString, example: Example)?
    private var requested: NSString?
    private(set) var worker: Task<Void, Never>?
    private let render: @Sendable (String) -> Example

    init(render: @escaping @Sendable (String) -> Example = { Example($0) }) {
        self.render = render
    }

    func text(for settings: Preferences) -> String? {
        guard let result, result.source == settings.dictionary as NSString else { return nil }
        switch settings.cleanup {
        case .off: return result.example.off
        case .instant: return result.example.instant
        case .ai: return nil
        }
    }

    func request(_ source: NSString) {
        requested = source
        guard worker == nil, result?.source != source else { return }
        // Compilation can't be interrupted. Keep only the latest request while
        // running, and never wait for a prewarming matcher on the main actor.
        worker = Task { [render] in
            while let current = requested, result?.source != current {
                let dictionary = current as String
                let example = await Task.detached(priority: .userInitiated) {
                    render(dictionary)
                }.value
                if requested == current { result = (current, example) }
            }
            worker = nil
        }
    }

    func cancel() {
        requested = nil
    }
}

private struct MicrophonePicker: View {
    @Binding var uid: String?
    @State private var inputs = InputDevices(devices: [], defaultUID: nil, lidClosed: false)

    private var subtitle: String {
        guard let selected = try? inputs.select(uid) else {
            return uid == nil ? "Choose a mic or open the lid." : "Microphone unavailable. Choose another."
        }
        if uid == nil { return "Using " + selected.name }
        if selected.bluetooth { return "Bluetooth can switch playback modes." }
        return "Only used by Mikrofon"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "mic").font(.system(size: 16)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text("Microphone").fontWeight(.medium)
                Hint(subtitle).lineLimit(2)
            }
            Spacer(minLength: 4)
            Picker("Microphone", selection: $uid) {
                Text("Automatic").tag(String?.none)
                Divider()
                ForEach(inputs.devices) { device in
                    let unavailable = device.builtIn && inputs.lidClosed
                    let suffix = unavailable ? " (lid closed)" : (device.bluetooth ? " (Bluetooth)" : "")
                    Text(device.name + suffix).tag(Optional(device.id)).disabled(unavailable)
                }
                if let uid, !inputs.devices.contains(where: { $0.id == uid }) {
                    Text("Disconnected").tag(Optional(uid)).disabled(true)
                }
            }
            .labelsHidden().pickerStyle(.menu).frame(width: 180)
            .help("Automatic uses a built-in or wired microphone and avoids Bluetooth. This setting only affects Mikrofon.")
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        inputs = InputDevices.snapshot()
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func surface() -> some View {
        self.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.09)))
    }
}

struct Editor: View {
    @Binding var text: String
    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 12.5)).lineSpacing(3)
            .scrollContentBackground(.hidden).autocorrectionDisabled()
            .padding(7).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.13)))
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let app: Dictation
    func makeNSView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.app = app
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ view: CaptureView, context: Context) {}

    final class CaptureView: NSView {
        weak var app: Dictation?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == kVK_Escape { app?.setRecordingShortcut(false) }
            else if let value = Shortcut.capture(event) { app?.setShortcut(value) }
            else { NSSound.beep() }
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            keyDown(with: event)
            return true
        }
        override func flagsChanged(with event: NSEvent) {
            if let shortcut = Shortcut.capture(event) { app?.setShortcut(shortcut) }
        }
        override func resignFirstResponder() -> Bool {
            DispatchQueue.main.async { [weak app] in
                if app?.recordingShortcut == true { app?.setRecordingShortcut(false) }
            }
            return true
        }
    }
}

private struct ConnectionView: View {
    @ObservedObject var app: Dictation
    @State private var draft: Connection
    @State private var newKey = ""
    @State private var message = ""
    @State private var confirmRemoval = false
    init(app: Dictation) {
        self.app = app
        _draft = State(initialValue: app.settings.connection)
    }

    private var savedKey: Bool {
        app.hasKey && (try? Endpoint(draft.endpoint).base) == app.settings.connection.endpoint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                GridRow {
                    Text("Base URL")
                    TextField(Keychain.openAI, text: $draft.endpoint)
                        .onChange(of: draft.endpoint) { _, _ in newKey = ""; message = "" }
                }
                GridRow {
                    Text("API key")
                    HStack {
                        SecureField(savedKey ? "Saved in Keychain" : "Enter a key", text: $newKey)
                        if savedKey {
                            Button {
                                confirmRemoval = true
                            } label: { Image(systemName: "trash") }
                            .help("Remove this key from Keychain")
                            .confirmationDialog("Remove the saved API key?", isPresented: $confirmRemoval) {
                                Button("Remove", role: .destructive) {
                                    do { try app.removeKey(); message = "Key removed." }
                                    catch { message = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                GridRow {
                    Text("API")
                    Picker("Transport", selection: $draft.transport) {
                        ForEach(Transport.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().pickerStyle(.segmented)
                    .onChange(of: draft.transport) { old, new in
                        if draft.model == old.defaultModel { draft.model = new.defaultModel }
                    }
                }
                GridRow {
                    Text("Model")
                    TextField(draft.transport.defaultModel, text: $draft.model)
                }
                GridRow {
                    Text("Languages")
                    TextField("Auto-detect  ·  e.g. en, es", text: $draft.languages)
                }
                if draft.transport == .realtime && ["gpt-live-transcribe", "gpt-realtime-whisper"].contains(draft.model) {
                    GridRow {
                        Text("Delay")
                        Picker("Delay", selection: $draft.delay) {
                            ForEach(Delay.allCases, id: \.self) { item in
                                Text(item == .minimal ? "Minimal (fastest)" : item.rawValue.capitalized)
                            }
                        }.labelsHidden()
                    }
                }
            }
            .textFieldStyle(.roundedBorder).autocorrectionDisabled()
            if draft.transport == .realtime {
                Divider()
                Toggle("Keep the connection warm", isOn: $app.settings.warmUp)
                Hint("Connect at launch and wake. Reuse for up to \(Transcriber.warmMinutes) idle minutes. Context and words go to this endpoint. The microphone stays off until you dictate.")
            } else {
                Hint("File upload sends a WAV after you stop. Use this for OpenAI-compatible providers without Realtime support.")
            }
        }
        .surface()
        .disabled(app.phase.busy)
        HStack {
            if !message.isEmpty { Hint(message).lineLimit(2) }
            else { Hint("Transcription keys are stored in Keychain per endpoint.") }
            Spacer()
            Button("Save connection") {
                do {
                    try app.saveConnection(draft, key: newKey)
                    newKey = ""
                    draft = app.settings.connection
                    message = "Connection saved."
                } catch { message = error.localizedDescription }
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(app.phase.busy)
        }
        .onDisappear { newKey = "" }
    }
}
