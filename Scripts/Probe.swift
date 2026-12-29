import AVFoundation

/// Send only synthetic speech and fixed examples. Never print credentials or raw server errors.
@main
enum Probe {
    @MainActor static func main() async {
        do {
            guard let key = try Keychain.transcription.read(Keychain.openAI) else { throw AppError.message("No test key saved.") }
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".build/speech.wav"),
                                       commonFormat: .pcmFormatInt16, interleaved: true)
            let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: audio)
            guard file.fileFormat.sampleRate == 24000, file.fileFormat.channelCount == 1 else { return }
            let data = Data(bytes: audio.int16ChannelData![0], count: Int(audio.frameLength) * 2)
            let s = Transcriber()
            var settings = Preferences()
            let cerebras = CommandLine.arguments.contains("--cerebras")
            if !cerebras {
                settings.cleanupEndpoint = nil
                settings.cleanupModel = AICleanup.luna
            }
            if CommandLine.arguments.contains("--file") {
                settings.connection.transport = .upload
                settings.connection.model = Transport.upload.defaultModel
            }
            if CommandLine.arguments.contains("--basic") {
                settings.cleanup = .off
                settings.connection.context = ""
                settings.dictionary = ""
            }
            let options = try SessionOptions(settings, key: key)
            let cleanup: AICleanup
            if cerebras {
                let key = try Keychain.cleanup.read(AICleanup.cerebras) ?? ""
                cleanup = try AICleanup(endpoint: Endpoint(AICleanup.cerebras), key: key)
            } else {
                cleanup = try AICleanup(endpoint: options.endpoint, key: key)
            }
            if CommandLine.arguments.contains("--prewarm") && settings.connection.transport == .realtime {
                let start = ProcessInfo.processInfo.systemUptime
                s.onReady = { print("Prewarm in \(Int((ProcessInfo.processInfo.systemUptime - start)*1000)) ms") }
                s.prepare(options)
                try await Task.sleep(for: .seconds(3))
            }
            let idleTest = CommandLine.arguments.contains("--after-idle")
            let count = idleTest || CommandLine.arguments.contains("--twice") ? 2 : 1
            for turn in 0..<count {
                if idleTest && turn == 1 {
                    print("Idle for 250 seconds to check reuse beyond four minutes.")
                    try await Task.sleep(for: .seconds(250))
                }
                let start = ProcessInfo.processInfo.systemUptime
                func elapsed() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
                var commit = 0
                var deltas = 0
                var atStop = 0
                var lastToken = 0
                var early: CleanupStart?
                if CommandLine.arguments.contains("--overlap") {
                    early = CleanupStart { text in
                        try await cleanup.run(text, settings: settings)
                    }
                }
                s.onReady = { print("ready +\(elapsed()) ms") }
                s.onPartial = { delta in
                    early?.append(delta)
                    if deltas == 0 { print("first delta +\(elapsed()) ms") }
                    deltas += 1
                    lastToken = elapsed()
                }
                let result: Result<String, Error> = await withCheckedContinuation { continuation in
                    s.begin(options) { continuation.resume(returning: $0) }
                    Task {
                        let packet = DictationPCM.captureBytes
                        let clock = ContinuousClock()
                        let began = clock.now
                        for begin in stride(from: 0, to: data.count, by: packet) {
                            let end = min(begin + packet, data.count)
                            let due = began + .nanoseconds(end * 1_000_000_000 / DictationPCM.bytesPerSecond)
                            try? await clock.sleep(until: due)
                            s.append(data[begin..<end])
                        }
                        commit = elapsed()
                        atStop = deltas
                        s.finish()
                        early?.start()
                    }
                }
                let text = try result.get()
                print("stop +\(commit) ms, \(atStop) deltas before stop, last delta +\(lastToken) ms")
                print("end-to-final \(elapsed() - commit) ms, \(deltas) deltas, synthetic transcript: \(text)")
                if let early {
                    if let job = early.matchingJob(for: text) {
                        let result = try await job.value
                        print("Early request matched. Stop to clean output: \(elapsed() - commit) ms. \(result)")
                    } else {
                        let result = try await cleanup.run(text, settings: settings)
                        print("Draft unavailable or changed. Stop to clean output: \(elapsed() - commit) ms. \(result)")
                    }
                }
            }
            s.cancel()
            if CommandLine.arguments.contains("--cleanup") {
                for raw in ["how far away is the moon",
                            "open the pull request on git hub and attach the pdf",
                            "book the room for tuesday scratch that wednesday period"] {
                    let start = ProcessInfo.processInfo.systemUptime
                    let cleaned = try await cleanup.run(raw, settings: settings)
                    print("Cleanup in \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms: \(cleaned)")
                }
            }
        } catch {
            print("Test failed: \(error.localizedDescription)")
            exit(1)
        }
    }
}
