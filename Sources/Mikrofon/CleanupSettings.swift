import SwiftUI

struct CleanupSettings: View {
    @ObservedObject var app: Dictation
    @State private var shared: Bool
    @State private var endpoint: String
    @State private var model: String
    @State private var key = ""
    @State private var message = ""
    @State private var confirmRemoval = false
    @State private var editingInstructions = false
    @State private var checking: Task<Void, Never>?

    init(app: Dictation) {
        self.app = app
        _shared = State(initialValue: app.settings.cleanupEndpoint == nil)
        _endpoint = State(initialValue: app.settings.cleanupEndpoint ?? AICleanup.cerebras)
        _model = State(initialValue: app.settings.cleanupModel)
    }

    private var savedKey: Bool {
        !shared && app.hasCleanupKey && (try? Endpoint.cleanup(endpoint).base) == app.settings.cleanupEndpoint
    }

    private var help: String {
        if !message.isEmpty { return message }
        if shared { return "Uses the endpoint and key from Connection." }
        if savedKey { return "Your cleanup key is saved separately in Keychain." }
        return "Enter a cleanup key or leave blank to reuse one saved for this URL."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Connection")
                    Picker("Cleanup connection", selection: $shared) {
                        Text("Separate").tag(false)
                        Text("Use transcription").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    .onChange(of: shared) { _, linked in
                        resetKey()
                        if linked && model == AICleanup.inkling { model = AICleanup.luna }
                        if !linked && model == AICleanup.luna && endpoint == AICleanup.cerebras { model = AICleanup.inkling }
                    }
                }
                if !shared {
                    GridRow {
                        Text("Base URL")
                        TextField(AICleanup.cerebras, text: $endpoint)
                            .accessibilityLabel("Cleanup base URL")
                            .onChange(of: endpoint) { _, _ in resetKey() }
                    }
                    GridRow {
                        Text("API key")
                        HStack {
                            SecureField(savedKey ? "Saved in Keychain" : "Cleanup API key", text: $key)
                                .accessibilityLabel("Cleanup API key")
                                .onChange(of: key) { _, value in if !value.isEmpty { message = "" } }
                            if savedKey {
                                Button { confirmRemoval = true } label: { Image(systemName: "trash") }
                                    .help("Remove the cleanup key from Keychain")
                                    .confirmationDialog("Remove the saved cleanup key?", isPresented: $confirmRemoval) {
                                        Button("Remove", role: .destructive) {
                                            do { try app.removeCleanupKey(); resetKey(); message = "Cleanup key removed." }
                                            catch { message = error.localizedDescription }
                                        }
                                    }
                            }
                        }
                    }
                } else {
                    GridRow {
                        Text("Base URL")
                        Text(app.settings.connection.endpoint).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                GridRow {
                    Text("Model")
                    HStack {
                        TextField("Model ID", text: $model)
                            .accessibilityLabel("Cleanup model")
                            .onChange(of: model) { _, _ in message = "" }
                        if model.trimmed == AICleanup.inkling {
                            Text("Low reasoning").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.textFieldStyle(.roundedBorder).autocorrectionDisabled()
            Divider()
            HStack {
                Button("Cerebras preset") {
                    shared = false
                    endpoint = AICleanup.cerebras
                    model = AICleanup.inkling
                    resetKey()
                }.buttonStyle(.link)
                Spacer()
                Button(checking == nil ? "Test" : "Testing…") { test() }
                    .help("Send one sample sentence with built-in instructions. Uses API credits.")
                Button("Save cleanup") { save() }.buttonStyle(.borderedProminent)
            }
            Hint(help).lineLimit(2)
        }
        .surface()
        .disabled(app.phase.busy || checking != nil)
        .onDisappear { checking?.cancel(); resetKey() }

        HStack(alignment: .top, spacing: 12) {
            if app.settings.connection.transport == .realtime {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Start AI cleanup at key release", isOn: $app.settings.overlapCleanup)
                    Hint("Sends the draft early. A changed final transcript can cost a second request.")
                }
            }
            Spacer(minLength: 0)
            Button("Instructions…") { editingInstructions = true }
        }
        .sheet(isPresented: $editingInstructions) { CleanupInstructions(app: app) }
    }

    private func resetKey() {
        key = ""
        message = ""
    }

    private func save() {
        do {
            try app.saveCleanup(endpoint: shared ? nil : endpoint, model: model, key: key)
            key = ""
            model = app.settings.cleanupModel
            if let saved = app.settings.cleanupEndpoint { endpoint = saved }
            message = "Cleanup saved."
        } catch { message = error.localizedDescription }
    }

    private func test() {
        checking = Task {
            defer { checking = nil }
            do {
                let client = try app.cleanupClient(endpoint: shared ? nil : endpoint, key: key)
                var sample = Preferences()
                sample.cleanupModel = model
                let start = ProcessInfo.processInfo.systemUptime
                let output = try await client.run("um can you check the notes", settings: sample)
                try Task.checkCancellation()
                guard !output.isEmpty else { throw AppError.message("The test returned no text.") }
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                message = "Test passed in \(ms) ms. Save to apply changes."
            } catch let error as AppError { message = error.localizedDescription }
            catch let error as Keychain.Failure { message = error.localizedDescription }
            catch { message = "Couldn’t reach the cleanup service. Check the URL and network." }
        }
    }
}

private struct CleanupInstructions: View {
    @ObservedObject var app: Dictation
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Cleanup instructions").font(.title2.bold())
            Editor(text: $app.settings.instructions).frame(height: 315)
                .accessibilityLabel("Cleanup instructions")
            Hint("The cleanup service receives your instructions and transcript. {{vocabulary}} adds dictionary spellings and {{context}} adds dictation context.")
            HStack {
                Button("Restore preset") { confirmReset = true }
                    .disabled(app.settings.instructions == Preset.instructions)
                    .confirmationDialog("Restore the original cleanup instructions?", isPresented: $confirmReset) {
                        Button("Restore", role: .destructive) { app.settings.instructions = Preset.instructions }
                    }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 560)
    }
}
