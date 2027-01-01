import Foundation
import Carbon.HIToolbox

/// Mono PCM16 shared by Core Audio, realtime transport and the speech probe.
enum DictationPCM {
    static let sampleRate = 24_000
    static let bytesPerSecond = sampleRate * 2
    static let captureBytes = bytesPerSecond / 50 // 20 ms
    static let packetBytes = captureBytes * 4    // 80 ms, flush immediately at key-up
    static let minimumBytes = bytesPerSecond / 10
}

enum AppError: LocalizedError, Equatable {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

enum Activation: String, Codable, CaseIterable {
    case adaptive = "Tap or hold"
    case hold = "Hold"
    case toggle = "Toggle"

    var help: String {
        switch self {
        case .adaptive: "Tap to start or stop. Hold for push-to-talk."
        case .hold: "Hold to dictate. Release to finish."
        case .toggle: "Press once to start and again to finish."
        }
    }
}

struct Shortcut: Codable, Equatable {
    var key: UInt32 = UInt32(kVK_Space)
    var modifiers: UInt32 = UInt32(controlKey | optionKey)
    var label = "Space"
    var title: String {
        var text = ""
        for (flag, name) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(flag) != 0 { text += name }
        }
        return text + label
    }
}

enum Transport: String, Codable, CaseIterable {
    case realtime = "Realtime"
    case upload = "File upload"

    var defaultModel: String {
        self == .realtime ? "gpt-live-transcribe" : "gpt-transcribe"
    }
}

enum Delay: String, CaseIterable, Codable {
    case minimal, low, medium, high, xhigh
}

struct Preferences: Codable, Equatable {
    var shortcut = Shortcut()
    var activation = Activation.adaptive
    var microphoneUID: String? // nil chooses a local microphone automatically
    var cleanup = CleanupMode.instant
    // Missing in older preferences. Codable decodes a missing optional as nil,
    // keeping those users on their existing transcription service until they opt in.
    var cleanupEndpoint: String? = AICleanup.cerebras
    var cleanupModel = AICleanup.inkling
    private var startCleanupEarly: Bool?
    var overlapCleanup: Bool {
        get { startCleanupEarly ?? false }
        set { startCleanupEarly = newValue }
    }
    var instructions = Preset.instructions
    var dictionary = Preset.dictionary
    var connection = Connection()
    // Backwards-compatible optional storage. Installing Clipdeck alone
    // doesn't grant it access to dictation history.
    private var clipdeckEnabled: Bool?
    var useClipdeck: Bool {
        get { clipdeckEnabled ?? false }
        set { clipdeckEnabled = newValue }
    }
    var showWidget = true
    var warmUp = true

    static func load() -> Preferences {
        guard let data = UserDefaults.standard.data(forKey: "preferences"),
              let settings = try? JSONDecoder().decode(Self.self, from: data)
        else { return Preferences() }
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "preferences")
        }
    }
}

struct Connection: Codable, Equatable {
    var endpoint = Keychain.openAI
    var transport = Transport.realtime
    var model = Transport.realtime.defaultModel
    var delay = Delay.minimal
    var languages = ""
    var context = Preset.context

    var languageCodes: [String] {
        languages.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
    }

    var sendsRealtimeKeywords: Bool { model == "gpt-live-transcribe" || model == "gpt-transcribe" }
    var sendsRealtimePrompt: Bool { model != "gpt-realtime-whisper" }

    func validated() throws -> Connection {
        var copy = self
        copy.endpoint = try Endpoint(endpoint).base
        copy.model = model.trimmed
        copy.context = context.trimmed
        copy.languages = languageCodes.joined(separator: ", ")
        guard !copy.model.isEmpty, !copy.model.contains(where: \.isNewline) else {
            throw AppError.message("Enter a transcription model ID.")
        }
        if transport == .upload && copy.model == "gpt-live-transcribe" {
            throw AppError.message("Use Realtime for GPT-Live-Transcribe.")
        }
        if languageCodes.contains(where: { $0.range(of: #"^[a-z]{2,3}(-[a-z]{2})?$"#, options: .regularExpression) == nil }) {
            throw AppError.message("Use language codes separated by commas, such as en, es.")
        }
        guard copy.context.count <= 800 else {
            throw AppError.message("Keep your context under 801 characters.")
        }
        return copy
    }
}

struct Endpoint: Equatable {
    let base: String
    let isLocal: Bool
    init(_ raw: String) throws {
        guard var parts = URLComponents(string: raw.trimmed), let host = parts.host?.lowercased(),
              !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, let scheme = parts.scheme?.lowercased(),
              !raw.contains("\\"), !parts.path.split(separator: "/").contains("..") else {
            throw AppError.message("Enter a base URL without credentials or query parameters.")
        }
        isLocal = ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && isLocal) else {
            throw AppError.message("Use HTTPS for remote endpoints. HTTP is allowed on localhost.")
        }
        parts.scheme = scheme
        parts.host = host
        while parts.path.last == "/" { parts.path.removeLast() }
        guard let url = parts.url else { throw AppError.message("Check the endpoint URL.") }
        base = url.absoluteString
    }

    /// Accept both a base URL and a Chat Completions URL copied from a provider.
    static func cleanup(_ raw: String) throws -> Endpoint {
        let endpoint = try Endpoint(raw)
        let suffix = "/chat/completions"
        guard endpoint.base.hasSuffix(suffix) else { return endpoint }
        return try Endpoint(String(endpoint.base.dropLast(suffix.count)))
    }

    func url(for mode: Transport) throws -> URL {
        guard var parts = URLComponents(string: base) else { throw AppError.message("Invalid endpoint.") }
        switch mode {
        case .realtime:
            parts.scheme = parts.scheme == "https" ? "wss" : "ws"
            parts.path += "/realtime"
            parts.queryItems = [URLQueryItem(name: "intent", value: "transcription")]
        case .upload:
            parts.path += "/audio/transcriptions"
        }
        guard let url = parts.url else { throw AppError.message("Invalid endpoint.") }
        return url
    }
}

struct SessionOptions: Equatable {
    let connection: Connection
    let endpoint: Endpoint
    let apiKey: String
    let words: [String]
    let cleanup: Bool

    init(_ settings: Preferences, key: String) throws {
        connection = try settings.connection.validated()
        endpoint = try Endpoint(connection.endpoint)
        guard !key.isEmpty || endpoint.isLocal else { throw AppError.message("Add your API key in Connection.") }
        apiKey = key
        words = Vocabulary.hints(settings.dictionary, prewarm: true)
        cleanup = settings.cleanup != .off
    }

    var prompt: String {
        var hints = [connection.context]
        if cleanup {
            hints.append("Dictation for written text in the speaker’s original language, with natural punctuation, sentence capitalization and no hesitation sounds.")
        }
        return hints.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Ignore only local hints. Context and cleanup affect the session through its prompt.
    func canReuseRealtimeSession(with other: Self) -> Bool {
        guard connection.transport == .realtime, endpoint == other.endpoint, apiKey == other.apiKey else { return false }
        var config = connection
        if !config.sendsRealtimePrompt { config.context = other.connection.context }
        return config == other.connection &&
            (!config.sendsRealtimePrompt || cleanup == other.cleanup) &&
            (!config.sendsRealtimeKeywords || words == other.words)
    }

    func request() throws -> URLRequest {
        var request = URLRequest(url: try endpoint.url(for: connection.transport))
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        return request
    }
}
