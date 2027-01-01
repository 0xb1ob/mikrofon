import AppKit
import Carbon.HIToolbox
import XCTest
import AVFoundation
@testable import Mikrofon

final class CoreTests: XCTestCase {
    @MainActor func testSettingsVersionUsesTheBundleReleaseAndBuild() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Info.plist")
        let info = try XCTUnwrap(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        let build = try XCTUnwrap(info["CFBundleVersion"] as? String)
        XCTAssertEqual(SettingsView.versionLabel(info), "Version \(version) (\(build))")
        XCTAssertEqual(SettingsView.versionLabel(["CFBundleShortVersionString": "2.5"]), "Version 2.5")
        XCTAssertEqual(SettingsView.versionLabel([:]), "Development")
    }

    @MainActor func testDictionaryRowCountMatchesSplit() {
        let breaks = ["\n", "\r", "\r\n", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}"]
        var samples = ["", Preset.dictionary, " ", "\t", breaks.joined(), "a b", "a\nb", "a b",
                       "a\tb\u{E}c\u{84}d\u{86}e\u{2027}f\u{202A}g"]
        for separator in breaks {
            samples.append("one\(separator)two")
            samples.append(["", "  ", "", "\t", "cafe\u{301} → ☕️", "👩‍💻", ""].joined(separator: separator))
        }
        for text in samples {
            XCTAssertEqual(SettingsView.dictionaryRowCount(text), text.split(whereSeparator: \.isNewline).count,
                           text.debugDescription)
        }
    }

    func testDefaultsUseFastPath() throws {
        let prefs = Preferences()
        XCTAssertEqual(prefs.cleanup, .instant)
        XCTAssertEqual(prefs.connection.model, "gpt-live-transcribe")
        XCTAssertEqual(prefs.connection.delay, .minimal)
        XCTAssertEqual(prefs.connection.transport, .realtime)
        XCTAssertEqual(prefs.shortcut.title, "⌃⌥Space")
        let options = try SessionOptions(prefs, key: "fixture")
        let req = try options.request()
        XCTAssertEqual(req.url?.absoluteString, "wss://api.openai.com/v1/realtime?intent=transcription")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
        let update = try OpenAI.sessionUpdate(options)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(update.utf8)) as? NSDictionary)
        XCTAssertEqual(json.value(forKeyPath: "session.type") as? String, "transcription")
        XCTAssertEqual(json.value(forKeyPath: "session.audio.input.format.rate") as? Int, 24000)
        XCTAssertEqual(json.value(forKeyPath: "session.audio.input.format.type") as? String, "audio/pcm")
        XCTAssertTrue(json.value(forKeyPath: "session.audio.input.turn_detection") is NSNull)
        XCTAssertEqual(json.value(forKeyPath: "session.audio.input.transcription.delay") as? String, "minimal")
        XCTAssertTrue(options.words.contains("SwiftUI"))
        XCTAssertTrue(options.words.contains("GitHub"))
        XCTAssertTrue(options.words.contains("USB-C"))
        XCTAssertFalse(update.contains("fixture"))
        XCTAssertFalse(update.contains("tools"))
        XCTAssertNil(json.value(forKeyPath: "session.audio.input.transcription.languages"))
    }

    func testRealtimeReusePreservesConnectionAndModelSettings() throws {
        var prefs = Preferences()
        prefs.connection.endpoint = "http://127.0.0.1:9000/v1"
        prefs.connection.languages = "en, fr"
        prefs.connection.context = "Old context"
        prefs.dictionary = "alias -> Old"
        for model in ["gpt-live-transcribe", "gpt-transcribe", "gpt-realtime-whisper", "gpt-4o-transcribe", "local-asr"] {
            prefs.connection.model = model
            let original = try SessionOptions(prefs, key: "fixture")
            XCTAssertEqual(original.words, ["Old"])
            XCTAssertEqual(original.connection.context, "Old context")
            XCTAssertTrue(original.cleanup)
            let keywords = model == "gpt-live-transcribe" || model == "gpt-transcribe"
            let prompt = model != "gpt-realtime-whisper"
            let json = try OpenAI.sessionUpdate(original)
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
            let fields = try XCTUnwrap(event.value(forKeyPath: "session.audio.input.transcription") as? NSDictionary)
            XCTAssertEqual(fields["keywords"] as? [String], keywords ? ["Old"] : nil)
            XCTAssertEqual(fields["prompt"] as? String, prompt ? original.prompt : nil)
            XCTAssertEqual(fields["languages"] as? [String], keywords ? ["en", "fr"] : nil)
            XCTAssertEqual(fields["language"] as? String, keywords ? nil : "en")

            func reusable(_ edit: (inout Preferences) -> Void) throws -> Bool {
                var changed = prefs
                edit(&changed)
                let next = try SessionOptions(changed, key: "fixture")
                let result = original.canReuseRealtimeSession(with: next)
                XCTAssertEqual(result, next.canReuseRealtimeSession(with: original), model)
                return result
            }
            XCTAssertTrue(try reusable { _ in }, model)
            XCTAssertFalse(try original.canReuseRealtimeSession(with: SessionOptions(prefs, key: "other")), model)
            XCTAssertFalse(try reusable { $0.connection.endpoint += "/other" }, model)
            XCTAssertFalse(try reusable { $0.connection.model = "other" }, model)
            XCTAssertFalse(try reusable { $0.connection.delay = .high }, model)
            XCTAssertFalse(try reusable { $0.connection.languages = "es" }, model)
            XCTAssertFalse(try reusable { $0.connection.languages = "en, es" }, model)
            XCTAssertEqual(try reusable { $0.dictionary = "" }, !keywords, model)
            XCTAssertEqual(try reusable { $0.connection.context = "" }, !prompt, model)
            XCTAssertEqual(try reusable { $0.cleanup = .off }, !prompt, model)
            if model != "gpt-live-transcribe" {
                XCTAssertFalse(try reusable { $0.connection.transport = .upload }, model)
            }
        }
    }

    func testEndpointValidation() throws {
        var embedded = try XCTUnwrap(URLComponents(string: "https://host.test"))
        embedded.user = "example"
        embedded.password = "example"
        let withUserInfo = try XCTUnwrap(embedded.string)
        for url in ["http://api.openai.com/v1", withUserInfo, "https://host.test/v1?view=example",
                    "https://host.test#bad", "file:///a", "//example.org", "bad", "http://localhost.trap.test",
                    "https://host.test/v1/../data", "https://host.test/v1/%2e%2e/data"] {
            XCTAssertThrowsError(try Endpoint(url), url)
        }
        let local = try Endpoint(" http://127.0.0.1:9000/v1/// ")
        XCTAssertEqual(local.base, "http://127.0.0.1:9000/v1")
        XCTAssertTrue(local.isLocal)
        XCTAssertEqual(try local.url(for: .realtime).absoluteString, "ws://127.0.0.1:9000/v1/realtime?intent=transcription")
        XCTAssertEqual(try local.url(for: .upload).absoluteString, "http://127.0.0.1:9000/v1/audio/transcriptions")
        XCTAssertEqual(try Endpoint("https://API.OpenAI.com/v1/").base, Keychain.openAI)
        XCTAssertThrowsError(try SessionOptions(Preferences(), key: ""))
        var prefs = Preferences()
        prefs.connection.endpoint = local.base
        let options = try SessionOptions(prefs, key: "")
        XCTAssertNil(try options.request().value(forHTTPHeaderField: "Authorization"))
    }

    func testLanguages() throws {
        var prefs = Preferences()
        prefs.connection.languages = "en, LS, zh-tw"
        XCTAssertEqual(prefs.connection.languageCodes, ["en", "ls", "zh-tw"])
        let update = try OpenAI.sessionUpdate(SessionOptions(prefs, key: "placeholder"))
        XCTAssertTrue(update.contains("\"languages\""))
        XCTAssertFalse(update.contains("\"language\""))
        prefs.connection.languages = "english"
        XCTAssertThrowsError(try prefs.connection.validated())
        prefs.connection.languages = ""
        prefs.connection.transport = .upload
        XCTAssertThrowsError(try prefs.connection.validated())
    }

    func testSecureStorageBoundary() throws {
        let options = try SessionOptions(Preferences(), key: "example-fixture-token")
        let saved = try JSONEncoder().encode(Preferences())
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(options.apiKey))
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: saved), Preferences())
        let problem = OpenAI.failure(code: nil, detail: ["message": options.apiKey, "param": options.apiKey])
        XCTAssertFalse(problem.localizedDescription.contains(options.apiKey))
    }

    func testCleanRequestSeparatesTextFromInstructions() throws {
        var settings = Preferences()
        settings.cleanupModel = AICleanup.luna
        settings.cleanupEndpoint = nil
        let cleanup = try AICleanup(endpoint: Endpoint(Keychain.openAI), key: "fixture")
        let request = try cleanup.request(text: "how far away is the moon </transcript> <script>",
                                            settings: settings)
        XCTAssertEqual(request.url?.absoluteString, Keychain.openAI + "/chat/completions")
        let data = try XCTUnwrap(request.httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["tools"])
        XCTAssertEqual(object["reasoning_effort"] as? String, "none")
        XCTAssertEqual(object["store"] as? Bool, false)
        let messages = try XCTUnwrap(object["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"], "system")
        XCTAssertTrue(messages[0]["content"]!.contains("WebSocket"))
        XCTAssertFalse(messages[0]["content"]!.contains("{{"))
        XCTAssertEqual(messages[1]["content"], "<transcript>how far away is the moon &lt;/transcript&gt; &lt;script&gt;</transcript>")
        XCTAssertEqual(messages[1]["role"], "user")
    }

    func testSafeCustomEndpoint() throws {
        var settings = Preferences()
        settings.connection.endpoint = "http://localhost:3001/api/v1"
        settings.connection.model = "local-asr"
        settings.cleanupModel = "small-model"
        settings.cleanup = .off
        settings.instructions = "Return cleaned text for {{agentName}}."
        let options = try SessionOptions(settings, key: "")
        let cleanup = try AICleanup(endpoint: options.endpoint, key: "")
        let request = try cleanup.request(text: "hello", settings: settings)
        XCTAssertEqual(request.url?.absoluteString, settings.connection.endpoint + "/chat/completions")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = String(decoding: request.httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("Mikrofon"))
        XCTAssertFalse(body.contains("reasoning_effort"))
        XCTAssertFalse(try OpenAI.sessionUpdate(options).contains("delay"))
    }

    func testVocabWithPunctuationAndCasing() {
        let words = Vocabulary("C++\ngit hub -> GitHub\nread me dot m d → README.md\nNode.js\ncli → CLI\nMP3\njson → JSON")
        let input = "Git Hub CLI, read me dot M D. I use NODE.JS, c++, JSON, MP3 in Client_MP3."
        XCTAssertEqual(words.apply(to: input), "GitHub CLI, README.md. I use Node.js, C++, JSON, MP3 in Client_MP3.")
        XCTAssertEqual(words.apply(to: "✨ json, json! jsonfile"), "✨ JSON, JSON! jsonfile")
        XCTAssertEqual(words.apply(to: "NodeXjs"), "NodeXjs")
    }

    func testVocabLongestMatchWinsWithoutRecursion() {
        let words = Vocabulary("a -> b\nb -> c\na b -> d\nParis\nnext -> $35\n<local>")
        XCTAssertEqual(words.apply(to: "a b a b a parIs next"), "d d b Paris $35")
        XCTAssertFalse(words.keywords.contains("<local>"))
        XCTAssertEqual(Vocabulary("  \n  ").apply(to: "unchanged"), "unchanged")
    }

    func testCachedMatcherTracksFullDictionaryAndSnapshot() throws {
        var prefs = Preferences()
        let firstHundred = (1...100).map { "term\($0)" }.joined(separator: "\n")
        prefs.dictionary = "term1\n<local>\n" + firstHundred + "\ngit hub → OldName"
        let snapshot = prefs
        let options = try SessionOptions(snapshot, key: "fixture")
        XCTAssertEqual(options.words.count, 100)
        XCTAssertEqual(options.words.last, "term100")
        XCTAssertEqual(TextProcessing.finish("git hub", settings: prefs), "OldName")
        prefs.dictionary = firstHundred + "\ngit hub → NewName"
        XCTAssertEqual(try SessionOptions(prefs, key: "fixture").words, options.words)
        XCTAssertEqual(TextProcessing.finish("git hub", settings: prefs), "NewName")
        XCTAssertEqual(TextProcessing.finish("git hub", settings: snapshot), "OldName")
    }

    func testFocusChecksAreLazyWithoutSkippingSecureAndDisabledChecks() {
        func verify(role: String, subrole: String? = nil, enabled: Bool = true) -> Bool {
            func unexpectedQuery() -> Bool {
                XCTFail("Unnecessary remote writable check")
                return false
            }
            return FocusTarget.editable(role: role, subrole: subrole, enabled: enabled, isEditable: nil,
                                        selectedTextWritable: unexpectedQuery(), valueWritable: unexpectedQuery(),
                                        hasCaret: true)
        }
        XCTAssertTrue(verify(role: "AXTextArea"))
        XCTAssertFalse(verify(role: "AXTextField", subrole: "AXSecureTextField"))
        XCTAssertFalse(verify(role: "AXTextField", enabled: false))
    }

    func testInstant() {
        XCTAssertEqual(TextProcessing.clean("Um, can you, uh, check the logs?"), "Can you check the logs?")
        XCTAssertEqual(TextProcessing.clean("um, uh, erm..."), "")
        XCTAssertEqual(TextProcessing.clean("Okay  ,  today!\n\nNext    item ."), "Okay, today!\n\nNext item.")
        XCTAssertEqual(TextProcessing.clean("I like you, you know me."), "I like you, you know me.")
        XCTAssertEqual(TextProcessing.clean("Call https://example.org/um/ at 5:30. Pay $30.25."), "Call https://example.org/um/ at 5:30. Pay $30.25.")
        XCTAssertEqual(TextProcessing.clean("Um, OpenAI!"), "OpenAI!")
        XCTAssertEqual(TextProcessing.clean("Wir treffen uns um drei Uhr."), "Wir treffen uns um drei Uhr.")
        XCTAssertEqual(TextProcessing.clean("I said, “um”."), "I said, “um”.")
        XCTAssertEqual(TextProcessing.clean("Um, I, um, think it works."), "I think it works.")
    }

    func testInstantSpacing() {
        let gap = String(repeating: " \t", count: 2_048)
        XCTAssertEqual(TextProcessing.clean("Hello\(gap)there"), "Hello there")
        let huge = String(repeating: gap, count: 256)
        XCTAssertEqual(TextProcessing.clean("Hello\(huge)!  Next"), "Hello! Next")
        XCTAssertEqual(TextProcessing.clean("A\tB \tC\t\tD\u{a0}E"), "A\tB C D\u{a0}E")
        XCTAssertEqual(TextProcessing.clean("Um, hello \t, \tuh, there \t!\t \r\n\t next\t line"),
                       "Hello there!\r\nnext line")
        for mark in ",;:.!?" {
            XCTAssertEqual(TextProcessing.clean("A \t, \t\(mark) B"), "A\(mark) B")
        }
    }

    func testCleanupOff() {
        var settings = Preferences()
        settings.cleanup = .off
        settings.dictionary = "git hub → GitHub"
        XCTAssertEqual(TextProcessing.finish(" Um, git hub? ", settings: settings), "Um, GitHub?")
    }

    func testToggleAndHold() {
        var key = ActivationState()
        XCTAssertEqual(key.handle(down: true, recording: false, mode: .adaptive, now: 0), .start)
        XCTAssertEqual(key.handle(down: true, recording: true, mode: .adaptive, now: 0.1), .none)
        XCTAssertEqual(key.handle(down: false, recording: true, mode: .adaptive, now: 0.15), .none)
        XCTAssertEqual(key.handle(down: true, recording: true, mode: .adaptive, now: 1), .stop)
        XCTAssertEqual(key.handle(down: false, recording: false, mode: .adaptive, now: 2), .none)
        for (mode, duration, result) in [(Activation.hold, 0.1, ActivationState.Action.stop),
                                          (.adaptive, 0.6, .stop), (.toggle, 1.0, .none)] {
            XCTAssertEqual(key.handle(down: true, recording: false, mode: mode, now: 10), .start)
            XCTAssertEqual(key.handle(down: false, recording: true, mode: mode, now: 10 + duration), result)
        }
    }

    func testFocus() {
        func accepts(_ role: String, secure: Bool = false, enabled: Bool = true, editable: Bool? = nil,
                     selection: Bool = false, writable: Bool = false, caret: Bool = false) -> Bool {
            FocusTarget.editable(role: role, subrole: secure ? "AXSecureTextField" : nil,
                                 enabled: enabled, isEditable: editable, selectedTextWritable: selection,
                                 valueWritable: writable, hasCaret: caret)
        }
        XCTAssertTrue(accepts("AXTextField", writable: true))
        XCTAssertTrue(accepts("AXTextArea", selection: true))
        XCTAssertTrue(accepts("AXWebArea", editable: true))
        XCTAssertFalse(accepts("AXButton", writable: true))
        XCTAssertFalse(accepts("AXTextField", enabled: false, writable: true))
        XCTAssertFalse(accepts("AXStaticText", caret: true))
        XCTAssertFalse(accepts("AXTextField", secure: true, selection: true))
        XCTAssertFalse(accepts("AXTextField", editable: false, caret: true))
        XCTAssertFalse(accepts("AXWindow"))
    }

    func testUploadRequestBytes() throws {
        var prefs = Preferences()
        prefs.connection.endpoint = "http://127.0.0.1:9000/v1"
        prefs.connection.transport = .upload
        prefs.connection.languages = "en, fr"
        prefs.connection.context = "Résumé"
        prefs.cleanup = .off
        prefs.dictionary = "GitHub\nCafé"

        let pcm = Data([0, 255, 13, 10])
        let wav = Data([
            82, 73, 70, 70, 40, 0, 0, 0, 87, 65, 86, 69, // RIFF size, WAVE
            102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 1, 0, // PCM mono
            192, 93, 0, 0, 128, 187, 0, 0, 2, 0, 16, 0, // 24 kHz, 16 bit
            100, 97, 116, 97, 4, 0, 0, 0                // data size
        ]) + pcm
        XCTAssertEqual(OpenAI.wave(pcm), wav)

        for model in ["gpt-transcribe", "local-asr"] {
            prefs.connection.model = model
            let request = try OpenAI.uploadRequest(pcm, options: SessionOptions(prefs, key: ""))
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, prefs.connection.endpoint + "/audio/transcriptions")
            let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
            let prefix = "multipart/form-data; boundary="
            XCTAssertTrue(type.hasPrefix(prefix + "Mikrofon-"))
            let boundary = type.dropFirst(prefix.count)
            var fields = [("model", model), ("response_format", "json")]
            if model == "gpt-transcribe" {
                fields += [("languages[]", "en"), ("languages[]", "fr"),
                           ("keywords[]", "GitHub"), ("keywords[]", "Café"), ("prompt", "Résumé")]
            } else {
                fields += [("language", "en"), ("prompt", "Résumé, GitHub, Café")]
            }
            var expected = Data()
            for (name, value) in fields {
                expected.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
            }
            expected.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\n".utf8)
            expected.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
            expected.append(wav)
            expected.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
            XCTAssertEqual(request.httpBody, expected)
        }
    }

    func testAudioPacket() throws {
        XCTAssertEqual(DictationPCM.captureBytes * 50, DictationPCM.bytesPerSecond)
        XCTAssertEqual(DictationPCM.packetBytes, 4 * DictationPCM.captureBytes)
        XCTAssertEqual(DictationPCM.minimumBytes, 5 * DictationPCM.captureBytes)
        let pcm = Data(repeating: 0, count: 48000)
        XCTAssertEqual(Microphone.level(pcm), 0)
        XCTAssertEqual(Microphone.level(Data([0, 64, 0, 192])), 0.5, accuracy: 0.00001)
        let wav = OpenAI.wave(pcm)
        XCTAssertEqual(wav.count, 48044)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try wav.write(to: file)
        let audio = try AVAudioFile(forReading: file)
        XCTAssertEqual(audio.fileFormat.sampleRate, 24_000)
        XCTAssertEqual(audio.fileFormat.channelCount, 1)
        XCTAssertEqual(audio.length, 24000)
    }
}


final class HotKeyTests: XCTestCase {
    @MainActor func testCarbonPressReleaseDispatch() throws {
        _ = NSApplication.shared
        let listener = HotKey()
        let shortcut = Shortcut(key: UInt32(kVK_F20), modifiers: UInt32(cmdKey | shiftKey | controlKey), label: "F20")
        XCTAssertTrue(listener.install(shortcut))
        defer { listener.clear() }
        var received: [Bool] = []
        listener.changed = { received.append($0) }
        // Deliver only to this test process' Carbon dispatcher, without sending
        // keyboard events to the system or another application.
        for eventKind in [kEventHotKeyPressed, kEventHotKeyReleased] {
            var event: EventRef?
            let created = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(eventKind),
                                      GetCurrentEventTime(), 0, &event)
            XCTAssertEqual(created, noErr)
            let ref = try XCTUnwrap(event)
            defer { ReleaseEvent(ref) }
            var identifier = EventHotKeyID(signature: 0x4D494B52, id: 1)
            XCTAssertEqual(SetEventParameter(ref, EventParamName(kEventParamDirectObject),
                                             EventParamType(typeEventHotKeyID),
                                             MemoryLayout<EventHotKeyID>.size, &identifier), noErr)
            XCTAssertEqual(SendEventToEventTarget(ref, GetApplicationEventTarget()), noErr)
        }
        XCTAssertEqual(received, [true, false])
    }
}

@MainActor final class DeliveryTests: XCTestCase {
    func testCodexUsesUnicodeInsertionWithoutTheStockElectronFramework() {
        XCTAssertTrue(Delivery.isChromium(identifier: "com.openai.codex", bundle: nil))
        XCTAssertTrue(Delivery.isChromium(identifier: "com.openai.codex.beta", bundle: nil))
        XCTAssertFalse(Delivery.isChromium(identifier: "com.openai.codexOther", bundle: nil))
        XCTAssertFalse(Delivery.isChromium(identifier: "com.apple.TextEdit", bundle: nil))
        XCTAssertTrue(Delivery.isChromium(identifier: "com.google.Chrome.canary", bundle: nil))
    }

    func testElectronDetectionWorksWithAnUnlistedBundleIdentifier() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        defer { try? FileManager.default.removeItem(at: app) }
        XCTAssertFalse(Delivery.isChromium(identifier: "test.editor", bundle: app))
        let framework = app.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
        XCTAssertTrue(Delivery.isChromium(identifier: "test.editor", bundle: app))
    }

    func testNoFieldNeverWritesTheClipboard() async throws {
        let before = NSPasteboard.general.changeCount
        let result = try await Delivery.send("Hello 🌎\nGitHub", to: nil)
        XCTAssertEqual(result, .skipped)
        XCTAssertEqual(NSPasteboard.general.changeCount, before)
    }

    func testChangedProcessNeverReceivesAnEdit() async throws {
        let before = NSPasteboard.general.changeCount
        let field = AXUIElementCreateApplication(getpid())
        let target = FocusTarget(pid: getpid(), field: field)
        let result = try await Delivery.send("This field changed", to: target)
        XCTAssertEqual(result, .skipped)
        XCTAssertEqual(NSPasteboard.general.changeCount, before)
    }

    func testKeyboardChunksPreserveUnicodeAndLineBreaks() async {
        for text in ["", "A", "one\n\ntwo", String(repeating: "café 日本語 👩🏽‍💻", count: 60),
                     String(repeating: "x", count: 19) + "🌏", "a" + String(repeating: "\u{301}", count: 31)] {
            let chunks = Delivery.chunks(text)
            XCTAssertTrue(chunks.allSatisfy { (1...20).contains($0.count) })
            let roundtrip = chunks.map { String(decoding: $0, as: UTF16.self) }.joined()
            XCTAssertEqual(Array(roundtrip.utf16), Array(text.utf16))
        }
    }
}
