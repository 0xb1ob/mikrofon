import Foundation

/// Do not forward credentials, audio or dictated text to redirect targets.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OpenAI {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.networkServiceType = .responsiveData
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func sessionUpdate(_ options: SessionOptions) throws -> String {
        let config = options.connection
        var transcription: [String: Any] = ["model": config.model]
        if config.model == "gpt-live-transcribe" || config.model == "gpt-realtime-whisper" {
            transcription["delay"] = config.delay.rawValue
        }
        if config.model == "gpt-live-transcribe" || config.model == "gpt-transcribe" {
            if !options.words.isEmpty { transcription["keywords"] = options.words }
            if !config.languageCodes.isEmpty { transcription["languages"] = config.languageCodes }
            if !options.prompt.isEmpty { transcription["prompt"] = options.prompt }
        } else {
            transcription["language"] = config.languageCodes.first
            if config.model != "gpt-realtime-whisper" && !options.prompt.isEmpty {
                transcription["prompt"] = options.prompt
            }
        }
        let input: [String: Any] = [
            "format": ["type": "audio/pcm", "rate": DictationPCM.sampleRate],
            "turn_detection": NSNull(), "transcription": transcription
        ]
        let session: [String: Any] = ["type": "transcription", "audio": ["input": input]]
        let data = try JSONSerialization.data(withJSONObject: ["type": "session.update", "session": session])
        return String(decoding: data, as: UTF8.self)
    }

    static func failure(code: Int?, detail: [String: Any]? = nil, cleanup: Bool = false) -> AppError {
        let reason = detail?["code"] as? String ?? ""
        let section = cleanup ? "Cleanup" : "Connection"
        if code == 401 || reason == "invalid_api_key" {
            return .message("The API key was rejected. Update it in \(section).")
        }
        if code == 403 { return .message("Access denied. Check project permissions for this model.") }
        if code == 429 || reason == "rate_limit_exceeded" || reason == "insufficient_quota" {
            return .message("Rate or usage limit reached. Check your API quota.")
        }
        if code == 404 || reason == "model_not_found" { return .message("Check the endpoint and model ID in \(section).") }
        if let code { return .message("The endpoint returned HTTP \(code). Check \(section).") }
        // Never display raw server messages. Some providers echo the bearer token.
        let param = detail?["param"] as? String ?? ""
        for field in ["keywords", "languages", "language", "prompt", "delay", "model", "turn_detection"] where param.contains(field) {
            return .message("The endpoint rejected the transcription setting “\(field)”.")
        }
        if reason == "input_audio_buffer_commit_empty" { return .message("No audio received. Hold the shortcut a little longer.") }
        return .message("Transcription failed. Check the model and endpoint.")
    }

    static func post(_ request: URLRequest, cleanup: Bool = false) async throws -> [String: Any] {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (200..<300).contains(status) else {
            throw failure(code: status, detail: object?["error"] as? [String: Any], cleanup: cleanup)
        }
        guard let object else { throw AppError.message("The endpoint returned an unexpected response.") }
        return object
    }

    private static func appendWaveHeader(pcmBytes: Int, to data: inout Data) {
        func write<T: FixedWidthInteger>(_ number: T) {
            var value = number.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        write(UInt32(36 + pcmBytes))
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(DictationPCM.sampleRate))
        write(UInt32(DictationPCM.bytesPerSecond))
        write(UInt16(2))
        write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(UInt32(pcmBytes))
    }

    static func wave(_ pcm: Data) -> Data {
        var data = Data()
        appendWaveHeader(pcmBytes: pcm.count, to: &data)
        data.append(pcm)
        return data
    }

    static func uploadRequest(_ pcm: Data, options: SessionOptions) throws -> URLRequest {
        var request = try options.request()
        let boundary = "Mikrofon-" + UUID().uuidString
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func append(_ string: String) { body.append(contentsOf: string.utf8) }
        func field(_ name: String, _ value: String) {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", options.connection.model)
        field("response_format", "json")
        if options.connection.model == "gpt-transcribe" {
            for language in options.connection.languageCodes { field("languages[]", language) }
            for word in options.words { field("keywords[]", word) }
            if !options.prompt.isEmpty { field("prompt", options.prompt) }
        } else {
            if let language = options.connection.languageCodes.first { field("language", language) }
            let prompt = ([options.prompt] + options.words).filter { !$0.isEmpty }.joined(separator: ", ")
            if !prompt.isEmpty { field("prompt", prompt) }
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        appendWaveHeader(pcmBytes: pcm.count, to: &body)
        let closing = "\r\n--\(boundary)--\r\n"
        body.reserveCapacity(body.count + pcm.count + closing.utf8.count)
        body.append(pcm)
        append(closing)
        request.httpBody = body
        return request
    }

    static func upload(_ pcm: Data, options: SessionOptions) async throws -> String {
        let request = try uploadRequest(pcm, options: options)
        let result = try await post(request)
        guard let text = result["text"] as? String else {
            throw AppError.message("No text in the transcription response.")
        }
        return text
    }
}
