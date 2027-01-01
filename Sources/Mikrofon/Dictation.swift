import AppKit
import AVFoundation
import SwiftUI

enum Phase: Equatable {
    case idle, recording, transcribing, cleaning, inserted, saved, issue, empty, cancelled

    var busy: Bool { self == .recording || self == .transcribing || self == .cleaning }
    var label: String {
        switch self {
        case .idle: "Ready"
        case .recording: "Listening"
        case .transcribing: "Transcribing"
        case .cleaning: "Cleaning up"
        case .inserted: "Inserted"
        case .saved: "Saved"
        case .issue: "Check settings"
        case .empty: "No speech"
        case .cancelled: "Cancelled"
        }
    }
}

enum SectionID: String, CaseIterable, Identifiable {
    case general = "General"
    case delivery = "Delivery"
    case cleanup = "Cleanup"
    case dictionary = "Dictionary"
    case connection = "Connection"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .delivery: "text.cursor"
        case .cleanup: "wand.and.stars"
        case .dictionary: "text.book.closed"
        case .connection: "cable.connector"
        }
    }
}

@MainActor
final class Dictation: ObservableObject {
    @Published var settings: Preferences {
        didSet {
            settings.save()
            if settings.cleanup != oldValue.cleanup { loadCleanupKey() }
            if settings.showWidget != oldValue.showWidget { onWidgetVisibility?(settings.showWidget) }
            if settings.warmUp != oldValue.warmUp && !phase.busy {
                if settings.warmUp { prepare() } else { transcriber.cancel() }
            }
        }
    }
    @Published private(set) var phase = Phase.idle {
        didSet { onPhase?(phase) }
    }
    @Published private(set) var detail = ""
    @Published private(set) var micAccess = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published private(set) var canPaste = AXIsProcessTrusted()
    @Published private(set) var hasKey = false
    @Published private(set) var hasCleanupKey = false
    @Published private(set) var lastPin: Clipdeck.Result?
    @Published private(set) var shortcutIssue = ""
    @Published var section = SectionID.general
    @Published var recordingShortcut = false

    var onPhase: ((Phase) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onWidgetVisibility: ((Bool) -> Void)?
    var showSettings: ((SectionID) -> Void)?
    var resetWidget: (() -> Void)?

    private let mic: AudioInput
    private let prepareVocabulary: @MainActor (String) async -> Vocabulary?
    private let pin: @MainActor (DictationRecord) async -> Clipdeck.Result
    var showUndelivered: ((String) -> Void)?
    private let captureFocus: @MainActor () -> Task<FocusTarget?, Never>
    private let sendOutput: @MainActor (String, FocusTarget?) async throws -> Delivery.Outcome
    private let transcriber = Transcriber()
    private lazy var hotKey = HotKey()
    private var activation = ActivationState()
    private var token = ""
    private var separateCleanup: AICleanup?
    private var turn = UUID()
    private var target: Task<FocusTarget?, Never>?
    private var autoStop: Task<Void, Never>?
    private(set) var delivery: Task<Void, Never>?
    private var feedback: Task<Void, Never>?
    private var earlyCleanup: CleanupStart?
    private var stoppedAt = 0.0
    private var received = 0
    private var loudest = 0.0

    var configured: Bool { hasKey || (try? Endpoint(settings.connection.endpoint).isLocal) == true }
    var needsCleanupKey: Bool {
        guard settings.cleanup == .ai, let base = settings.cleanupEndpoint else { return false }
        return !hasCleanupKey && (try? Endpoint.cleanup(base).isLocal) != true
    }
    var permissionNeeded: Bool { micAccess != .authorized || !canPaste }
    var status: String {
        if phase.busy { return phase.label }
        if !configured { return "Add an API key" }
        if needsCleanupKey { return "Add a cleanup key" }
        if micAccess != .authorized { return "Allow microphone" }
        if !canPaste { return "Enable insertion" }
        return "Ready to dictate"
    }

    init(settings: Preferences = .load(), mic: AudioInput = Microphone(),
         prepareVocabulary: @escaping @MainActor (String) async -> Vocabulary? = Vocabulary.prepared,
         pin: @escaping @MainActor (DictationRecord) async -> Clipdeck.Result = {
             await Clipdeck.save($0, to: Clipdeck.discover())
         },
         captureFocus: @escaping @MainActor () -> Task<FocusTarget?, Never> = { Delivery.capture() },
         sendOutput: @escaping @MainActor (String, FocusTarget?) async throws -> Delivery.Outcome = {
             try await Delivery.send($0, to: $1)
         }) {
        self.settings = settings
        self.mic = mic
        self.prepareVocabulary = prepareVocabulary
        self.pin = pin
        self.captureFocus = captureFocus
        self.sendOutput = sendOutput
        self.micAccess = mic.authorization
    }

    func startApp() {
        hotKey.changed = { [weak self] down in self?.keyEvent(down) }
        registerShortcut()
        // Let Core Audio discover devices before the first key press, with no active audio stream.
        DispatchQueue.global(qos: .utility).async { _ = InputDevices.snapshot() }
        loadKey()
        loadCleanupKey()
        prepare()
    }

    func reloadPermissions() {
        let old = canPaste
        canPaste = AXIsProcessTrusted()
        micAccess = mic.authorization
        if old != canPaste && settings.shortcut.isRightModifier && !recordingShortcut { registerShortcut() }
    }

    func allowMicrophone() {
        if micAccess == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.reloadPermissions()
                    self?.prepare()
                }
            }
        } else { openPrivacy("Microphone") }
    }

    func allowPaste() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacy("Accessibility") }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func loadKey() {
        token = ""
        do { token = try Keychain.transcription.read(settings.connection.endpoint) ?? "" }
        catch { detail = error.localizedDescription }
        hasKey = !token.isEmpty
    }

    func saveConnection(_ config: Connection, key: String) throws {
        guard !phase.busy else { throw AppError.message("Finish dictation before changing the connection.") }
        let config = try config.validated()
        if !key.trimmed.isEmpty { try Keychain.transcription.save(key, for: config.endpoint) }
        let saved = try Keychain.transcription.read(config.endpoint) ?? ""
        guard try !saved.isEmpty || Endpoint(config.endpoint).isLocal else {
            throw AppError.message("Add a key for this endpoint. Keys are kept separately.")
        }
        transcriber.cancel()
        settings.connection = config
        token = saved
        hasKey = !saved.isEmpty
        detail = ""
        prepare()
    }

    func removeKey() throws {
        guard !phase.busy else { throw AppError.message("Finish dictation before removing the key.") }
        try Keychain.transcription.remove(settings.connection.endpoint)
        transcriber.cancel()
        token = ""
        hasKey = false
    }

    private func loadCleanupKey() {
        separateCleanup = nil
        hasCleanupKey = false
        guard settings.cleanup == .ai, let base = settings.cleanupEndpoint else { return }
        do {
            separateCleanup = try cleanupClient(endpoint: base, key: "")
            hasCleanupKey = separateCleanup?.hasKey == true
        } catch { detail = error.localizedDescription }
    }

    /// Resolves a settings draft without ever using the audio key for a separate URL.
    func cleanupClient(endpoint: String?, key: String) throws -> AICleanup {
        guard let endpoint else {
            return try AICleanup(endpoint: Endpoint(settings.connection.endpoint), key: token)
        }
        let url = try Endpoint.cleanup(endpoint)
        let value = key.trimmed.isEmpty ? try Keychain.cleanup.read(url.base) ?? "" : key.trimmed
        return try AICleanup(endpoint: url, key: value)
    }

    func saveCleanup(endpoint: String?, model: String, key: String) throws {
        guard !phase.busy else { throw AppError.message("Finish dictation before changing cleanup.") }
        let model = try AICleanup.validatedModel(model)
        let client = try cleanupClient(endpoint: endpoint, key: key)
        if endpoint != nil, !key.trimmed.isEmpty {
            try Keychain.cleanup.save(key, for: client.endpoint.base)
        }
        var updated = settings
        updated.cleanupEndpoint = endpoint == nil ? nil : client.endpoint.base
        updated.cleanupModel = model
        separateCleanup = endpoint == nil ? nil : client
        hasCleanupKey = separateCleanup?.hasKey == true
        settings = updated
        detail = ""
    }

    func removeCleanupKey() throws {
        guard !phase.busy else { throw AppError.message("Finish dictation before removing the key.") }
        guard let endpoint = settings.cleanupEndpoint else { return }
        try Keychain.cleanup.remove(Endpoint.cleanup(endpoint).base)
        separateCleanup = nil
        hasCleanupKey = false
    }

    func prepare() {
        guard !phase.busy, settings.warmUp, configured, micAccess == .authorized,
              let options = try? SessionOptions(settings, key: token) else { return }
        transcriber.prepare(options)
    }

    func setRecordingShortcut(_ recording: Bool) {
        recordingShortcut = recording
        if recording { hotKey.clear(); activation = ActivationState() }
        else { registerShortcut() }
    }

    func setShortcut(_ shortcut: Shortcut) {
        recordingShortcut = false
        if hotKey.install(shortcut) {
            settings.shortcut = shortcut
            shortcutIssue = ""
        } else {
            registerShortcut()
            shortcutIssue = shortcut.isRightModifier && !AXIsProcessTrusted()
                ? "Enable Accessibility to use a single modifier." : "Shortcut in use. Try another combination."
        }
    }

    private func registerShortcut() {
        shortcutIssue = hotKey.install(settings.shortcut) ? "" : "Shortcut unavailable. Choose another or use the widget."
    }

    private func keyEvent(_ down: Bool) {
        guard !recordingShortcut else { return }
        let action = activation.handle(down: down, recording: phase == .recording,
                                       mode: settings.activation, now: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .start: if !phase.busy { start() }
        case .stop: stop()
        case .none: break
        }
    }

    func toggle() {
        if phase == .recording { stop() }
        else if !phase.busy { start() }
    }

    private func start() {
        reloadPermissions()
        guard configured else { showSettings?(.connection); return }
        guard micAccess == .authorized else {
            showSettings?(.general)
            if micAccess == .notDetermined { allowMicrophone() }
            return
        }
        let snapshot = settings
        let config: SessionOptions
        do { config = try SessionOptions(snapshot, key: token) }
        catch { report(.issue, error.localizedDescription); return }
        feedback?.cancel()
        let id = UUID()
        turn = id
        stoppedAt = 0
        received = 0
        loudest = 0
        target = captureFocus()
        phase = .recording
        mic.start(preferredUID: snapshot.microphoneUID, output: { [weak self] bytes, level in
            guard let self, self.turn == id else { return }
            self.received += bytes.count
            self.loudest = max(level, self.loudest)
            self.onLevel?(level)
            self.transcriber.append(bytes)
        }, failure: { [weak self] error in
            guard let self, self.turn == id else { return }
            self.abort(error.localizedDescription)
        })
        let cleanup = AICleanup.forTurn(snapshot, transcription: config, separate: separateCleanup)
        if let cleanup, snapshot.overlapCleanup, config.connection.transport == .realtime {
            let early = CleanupStart { text in
                try await cleanup.run(text, settings: snapshot)
            }
            earlyCleanup = early
            transcriber.onPartial = { [weak early] in early?.append($0) }
            transcriber.onReady = { [weak early] in early?.cancel() }
        }
        transcriber.begin(config) { [weak self] result in
            guard let self, self.turn == id else { return }
            switch result {
            case .success(let raw): self.process(raw, settings: snapshot, cleanup: cleanup, id: id)
            case .failure(let error): self.abort(error.localizedDescription)
            }
        }
        autoStop = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, self.turn == id else { return }
            if self.received == 0 { self.abort("No input from the microphone. Check Sound settings."); return }
            do { try await Task.sleep(for: .seconds(471)) } catch { return }
            if self.turn == id { self.stop() }
        }
    }

    func stop() {
        guard phase == .recording else { return }
        stoppedAt = ProcessInfo.processInfo.systemUptime
        phase = .transcribing
        autoStop?.cancel()
        let id = turn
        mic.stop { [weak self] in
            guard let self, self.turn == id else { return }
            guard self.received >= DictationPCM.minimumBytes && self.loudest > 0.0001 else {
                self.abort("No speech detected.", phase: .empty)
                return
            }
            self.transcriber.finish()
            self.earlyCleanup?.start()
        }
    }

    private func process(_ raw: String, settings snapshot: Preferences, cleanup: AICleanup?, id: UUID) {
        let pending = earlyCleanup?.matchingJob(for: raw)
        let finalTime = ProcessInfo.processInfo.systemUptime
        let latency = Int((finalTime - stoppedAt) * 1000)
        if !snapshot.warmUp { transcriber.cancel() }
        delivery = Task { [weak self, target, prepareVocabulary] in
            guard self?.turn == id else { return }
            guard let vocabulary = await prepareVocabulary(snapshot.dictionary),
                  let self, !Task.isCancelled, self.turn == id else { return }
            let text: String
            let note: String
            if let cleanup {
                let result = await self.finishAI(raw, pending: pending, applyDictionary: vocabulary.apply) {
                    try await cleanup.run($0, settings: snapshot)
                }
                guard let result else { return }
                text = result.text
                note = result.usedAI
                    ? " · AI \(Int((ProcessInfo.processInfo.systemUptime - finalTime) * 1000)) ms"
                    : " · AI unavailable, used Instant"
            } else {
                text = TextProcessing.finish(raw, cleanup: snapshot.cleanup, vocabulary: vocabulary)
                note = snapshot.cleanup == .ai ? " · Check Cleanup settings, used Instant" : ""
            }
            guard !Task.isCancelled && self.turn == id else { return }
            self.target = nil
            guard !text.isEmpty else { self.report(.empty, "No speech detected."); return }
            let original = await target?.value
            guard !Task.isCancelled && self.turn == id else { return }
            let record = DictationRecord(text, id: id)
            // Start both deliveries together. Insertion never waits for a
            // Clipdeck launch, signature verification, or database write.
            let storage = snapshot.useClipdeck ? Task { await self.pin(record) } : nil
            let outcome = (try? await self.sendOutput(text, original)) ?? .unconfirmed
            guard !Task.isCancelled, self.turn == id else { return }
            let timing = " · Transcription \(latency) ms\(note)"
            if outcome == .inserted {
                self.report(.inserted, outcome.rawValue + timing)
            }
            let pinResult = await storage?.value
            guard !Task.isCancelled, self.turn == id else { return }
            self.lastPin = pinResult
            let destination = pinResult.map { " · " + $0.label } ?? ""
            let summary = outcome.rawValue + destination + timing
            if outcome == .inserted {
                self.detail = summary
            } else if pinResult == .saved {
                self.report(.saved, summary)
            } else {
                self.report(.issue, summary)
                self.showUndelivered?(text)
            }
        }
    }

    func finishAI(_ raw: String, pending: Task<String, Error>?, applyDictionary: (String) -> String,
                  request: @MainActor (String) async throws -> String) async -> (text: String, usedAI: Bool)? {
        // Dictionary replacements are nonempty. Instant alone can rule out filler-only
        // input, so defer the dictionary pass until we know which text to deliver.
        let fallback = TextProcessing.clean(raw)
        guard !fallback.isEmpty else { return ("", false) }
        let id = turn
        phase = .cleaning
        guard !Task.isCancelled, turn == id else { return nil }
        let cleaned: String?
        if let pending {
            cleaned = try? await pending.value
        } else {
            cleaned = try? await request(raw)
        }
        guard !Task.isCancelled, turn == id else { return nil }
        return (applyDictionary(cleaned ?? fallback), cleaned != nil)
    }

    func cancel() { abort("Dictation cancelled.", phase: .cancelled) }

    private func abort(_ message: String, phase: Phase = .issue) {
        turn = UUID()
        target?.cancel()
        target = nil
        autoStop?.cancel()
        delivery?.cancel()
        mic.stop {}
        transcriber.cancel()
        report(phase, message)
    }

    private func report(_ state: Phase, _ message: String) {
        earlyCleanup?.cancel()
        earlyCleanup = nil
        transcriber.onReady = nil
        transcriber.onPartial = nil
        feedback?.cancel()
        detail = message
        phase = state
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(state == .issue ? 5 : 1.35)) } catch { return }
            self?.phase = .idle
        }
    }

    func suspend() {
        if phase.busy { cancel() }
        else { transcriber.cancel() }
        activation = ActivationState()
    }
}
