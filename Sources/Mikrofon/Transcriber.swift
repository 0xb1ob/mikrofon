import Foundation

/// One manual commit at a time. Audio keeps arriving during the handshake and
/// while a previous packet is in flight. Always drain in order before committing.
@MainActor
final class Transcriber {
    typealias Completion = (Result<String, Error>) -> Void
    private var completion: Completion?
    var onPartial: ((String) -> Void)?
    var onReady: (() -> Void)?
    private var socket: URLSessionWebSocketTask?
    private var options: SessionOptions?
    private var pcm = Data()
    private var offset = 0
    private var ready = false
    private var canAppend = false
    private var sending = false
    private var finishBy: SuspendingClock.Instant?
    private var stopped: Bool { finishBy != nil }
    private var committed = false
    private var retried = false
    private var itemID: String?
    private var earlyResults: [String: String] = [:]
    private var timer: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var opened = Date.distantPast
    static let byteLimit = DictationPCM.bytesPerSecond * 60 * 8
    static let warmMinutes = 15
    private let pipelineAudio: (SessionOptions) -> Bool
    private let sleepUntil: @MainActor (SuspendingClock.Instant) async throws -> Void

    init(pipelineAudio: @escaping (SessionOptions) -> Bool = {
        $0.endpoint.base == Keychain.openAI && $0.connection.model == "gpt-live-transcribe"
    }, sleepUntil: @escaping @MainActor (SuspendingClock.Instant) async throws -> Void = {
        try await SuspendingClock().sleep(until: $0, tolerance: .milliseconds(10))
    }) {
        self.pipelineAudio = pipelineAudio
        self.sleepUntil = sleepUntil
    }

    /// Warm up once on launch or setup. Idle sessions expire without reconnecting.
    func prepare(_ config: SessionOptions) {
        guard completion == nil, config.connection.transport == .realtime else { return }
        if socket != nil, options?.canReuseRealtimeSession(with: config) == true {
            options = config
            return
        }
        close()
        options = config
        finishBy = nil
        connect(config)
    }

    func begin(_ config: SessionOptions, completion: @escaping Completion) {
        precondition(self.completion == nil)
        timer?.cancel()
        if options?.canReuseRealtimeSession(with: config) != true || Date().timeIntervalSince(opened) > 45 * 60 {
            close()
        }
        options = config
        self.completion = completion
        pcm = Data()
        offset = 0
        retried = false
        itemID = nil
        earlyResults.removeAll()
        finishBy = nil
        committed = false
        if config.connection.transport == .realtime {
            if ready { onReady?() }
            else if socket == nil { connect(config) }
            else { deadline(.now + .seconds(12)) }
        }
    }

    func append(_ bytes: Data) {
        guard completion != nil, !stopped, !bytes.isEmpty else { return }
        guard pcm.count + bytes.count <= Self.byteLimit else {
            fail(AppError.message("Dictation exceeded eight minutes."))
            return
        }
        pcm.append(bytes)
        pump()
    }

    func finish() {
        guard completion != nil, !stopped, let options else { return }
        guard pcm.count >= DictationPCM.minimumBytes else {
            fail(AppError.message("No speech captured. Hold the shortcut a little longer."))
            return
        }
        let realtime = options.connection.transport == .realtime
        let end = SuspendingClock.now + .seconds(realtime ? 20 : 45)
        finishBy = end
        deadline(end)
        if realtime {
            pump()
        } else {
            upload = Task { [weak self, pcm] in
                do {
                    let text = try await OpenAI.upload(pcm, options: options)
                    if !Task.isCancelled { self?.succeed(text) }
                } catch {
                    if !Task.isCancelled { self?.fail(error) }
                }
            }
        }
    }

    func cancel() {
        completion = nil
        pcm = Data()
        close()
    }

    private func close() {
        timer?.cancel()
        upload?.cancel()
        upload = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        ready = false
        canAppend = false
        sending = false
        options = nil
        earlyResults.removeAll()
    }

    private func deadline(_ end: SuspendingClock.Instant) {
        timer?.cancel()
        timer = Task { [weak self, sleepUntil] in
            do { try await sleepUntil(end) } catch { return }
            guard !Task.isCancelled, let self else { return }
            if self.completion != nil {
                self.fail(AppError.message("Transcription timed out. Check your connection."))
            } else { self.close() }
        }
    }

    private func succeed(_ text: String) {
        let callback = completion
        completion = nil
        pcm = Data()
        upload = nil
        earlyResults.removeAll()
        // Keep the authenticated session warm briefly. No idle audio is sent.
        if socket != nil && itemID != nil { deadline(.now + .seconds(Self.warmMinutes * 60)) } else { close() }
        callback?(.success(text.trimmed))
    }

    private func fail(_ error: Error) {
        let callback = completion
        cancel()
        callback?(.failure(error))
    }

    private func connect(_ config: SessionOptions) {
        do {
            let ws = OpenAI.session.webSocketTask(with: try config.request())
            socket = ws
            opened = Date()
            ws.priority = URLSessionTask.highPriority
            ws.maximumMessageSize = 2 * 1024 * 1024
            // A replay handshake and its final reply share the original key-up budget.
            let handshake = SuspendingClock.now + .seconds(12)
            deadline(min(handshake, finishBy ?? handshake))
            ws.resume()
            let update = try OpenAI.sessionUpdate(config)
            Task { [weak self] in
                do {
                    try await ws.send(.string(update))
                    guard self?.socket === ws else { return }
                    // The authenticated WebSocket preserves message order. For
                    // OpenAI live dictation, let the first audio follow the
                    // configuration while its acknowledgement is in transit.
                    // A commit always waits for session.updated.
                    if self?.pipelineAudio(config) == true {
                        self?.canAppend = true
                        self?.pump()
                    }
                    while self?.socket === ws {
                        let message = try await ws.receive()
                        guard self?.socket === ws else { return }
                        switch message {
                        case .string(let value): try self?.receive(Data(value.utf8))
                        case .data(let data): try self?.receive(data)
                        @unknown default: break
                        }
                    }
                } catch { self?.disconnected(ws, error) }
            }
        } catch { fail(error) }
    }

    private func disconnected(_ ws: URLSessionWebSocketTask, _ error: Error) {
        guard socket === ws else { return }
        guard completion != nil, let options else { close(); return }
        if let status = (ws.response as? HTTPURLResponse)?.statusCode, status >= 300 {
            fail(OpenAI.failure(code: status))
        } else if !retried && !committed && ready {
            // A short-lived warm socket can be closed by a proxy. Replay only
            // before commit, when there is no possibility of duplicate output.
            close()
            self.options = options
            offset = 0
            retried = true
            connect(options)
        } else {
            fail(AppError.message("Couldn’t connect to Realtime (\((error as NSError).code)). Check your network, key and endpoint."))
        }
    }

    // Keep small capture buffers to preserve the last syllable, but coalesce
    // live audio to avoid scheduling a network write for every callback.
    private var hasPacket: Bool {
        let pending = pcm.count - offset
        return pending >= DictationPCM.packetBytes || (stopped && pending > 0)
    }

    private var nextPacketEnd: Int {
        // Drain whole seconds already queued for OpenAI live (64,047 bytes
        // including Base64 and JSON). Keep the 200 ms cap for smaller queues
        // and custom providers, which may have lower message limits.
        let second = DictationPCM.bytesPerSecond
        if pcm.count - offset >= second, let options, pipelineAudio(options) {
            return offset + second
        }
        return min(pcm.count, offset + second / 5)
    }

    private func pump() {
        guard let ws = socket, canAppend, !sending, !committed, completion != nil,
              hasPacket || (stopped && ready) else { return }
        sending = true
        Task { [weak self] in
            guard let self else { return }
            do {
                // A single writer drains any handshake backlog and sends the
                // commit immediately after the last in-flight frame.
                while self.socket === ws && self.completion != nil {
                    if self.hasPacket {
                        let end = self.nextPacketEnd
                        let audio = self.pcm[self.offset..<end].base64EncodedString()
                        self.offset = end
                        try await ws.send(.string(#"{"type":"input_audio_buffer.append","audio":"\#(audio)"}"#))
                    } else if self.stopped && self.ready && !self.committed {
                        self.committed = true
                        try await ws.send(.string(#"{"type":"input_audio_buffer.commit"}"#))
                    } else { break }
                }
                if self.socket === ws { self.sending = false }
            } catch { self.disconnected(ws, error) }
        }
    }

    private func receive(_ data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return }
        let id = object["item_id"] as? String
        switch type {
        case "session.updated", "transcription_session.updated":
            ready = true
            canAppend = true
            if completion == nil { deadline(.now + .seconds(Self.warmMinutes * 60)) }
            else if let finishBy { deadline(finishBy) }
            else { timer?.cancel() }
            onReady?()
            pump()
        case "error", "conversation.item.input_audio_transcription.failed":
            fail(OpenAI.failure(code: nil, detail: object["error"] as? [String: Any]))
        case "conversation.item.input_audio_transcription.delta":
            if completion != nil, let delta = object["delta"] as? String { onPartial?(delta) }
        case "input_audio_buffer.committed":
            guard committed, completion != nil, let id else { return }
            itemID = id
            if let text = earlyResults[id] { succeed(text) }
        case "conversation.item.input_audio_transcription.completed":
            guard committed, completion != nil, let text = object["transcript"] as? String else { return }
            if let id, itemID == nil {
                earlyResults[id] = text
            } else if id == itemID { succeed(text) }
        default: break
        }
    }
}
