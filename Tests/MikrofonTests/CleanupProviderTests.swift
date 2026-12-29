import XCTest
@testable import Mikrofon

final class CleanupProviderTests: XCTestCase {
    func testCerebrasUsesLowReasoningAndNeverReceivesTheAudioCredential() throws {
        var settings = Preferences()
        XCTAssertEqual(settings.cleanup, .instant)
        XCTAssertEqual(settings.cleanupEndpoint, "https://api.cerebras.ai/v1")
        XCTAssertEqual(settings.cleanupModel, "inkling-2-small")
        settings.cleanup = .ai
        let audio = try SessionOptions(settings, key: "speech-fixture")
        let separate = try AICleanup(endpoint: Endpoint(AICleanup.cerebras), key: "cleanup-fixture")
        let client = try XCTUnwrap(AICleanup.forTurn(settings, transcription: audio, separate: separate))
        let request = try client.request(text: "Please keep this a question?", settings: settings)
        XCTAssertEqual(request.url?.absoluteString, "https://api.cerebras.ai/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cleanup-fixture")
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(request.httpBody)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "inkling-2-small")
        XCTAssertEqual(object["reasoning_effort"] as? String, "low")
        for field in ["store", "tools", "audio", "instructions"] { XCTAssertNil(object[field]) }
        let stream = try audio.request()
        XCTAssertEqual(stream.url?.host, "api.openai.com")
        XCTAssertEqual(stream.value(forHTTPHeaderField: "Authorization"), "Bearer speech-fixture")
        var upload = settings
        upload.connection.transport = .upload
        upload.connection.model = Transport.upload.defaultModel
        XCTAssertEqual(try SessionOptions(upload, key: "speech-fixture").request().url?.absoluteString,
                       Keychain.openAI + "/audio/transcriptions")
        for data in [body, try JSONEncoder().encode(settings), Data(try OpenAI.sessionUpdate(audio).utf8)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("-fixture"))
        }
        XCTAssertNotEqual(Keychain.cleanup.service, Keychain.transcription.service)
        XCTAssertEqual(Keychain.transcription.service, "local.mikrofon.dictation.api")
    }

    func testOldSettingsKeepTheirExplicitModelAndSharedConnection() throws {
        var old = Preferences()
        old.cleanup = .ai
        old.cleanupModel = "gpt-6-luna"
        old.instructions = "Keep this text."
        old.dictionary = "TestWord"
        old.overlapCleanup = true
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        data.removeValue(forKey: "cleanupEndpoint")
        let upgraded = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: data))
        XCTAssertNil(upgraded.cleanupEndpoint)
        old.cleanupEndpoint = nil
        XCTAssertEqual(upgraded, old)
        let audio = try SessionOptions(upgraded, key: "audio-fixture")
        let wrong = try AICleanup(endpoint: Endpoint(AICleanup.cerebras), key: "other-fixture")
        let client = try XCTUnwrap(AICleanup.forTurn(upgraded, transcription: audio, separate: wrong))
        let request = try client.request(text: "Hi", settings: upgraded)
        XCTAssertEqual(request.url?.host, "api.openai.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer audio-fixture")
        XCTAssertEqual(upgraded, try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(upgraded)))
    }

    func testNoCrossEndpointReuseEvenAtTheSameOrigin() throws {
        var settings = Preferences()
        settings.cleanup = .ai
        settings.cleanupEndpoint = Keychain.openAI
        let audio = try SessionOptions(settings, key: "transcription")
        XCTAssertNil(AICleanup.forTurn(settings, transcription: audio, separate: nil))
        let secondary = try AICleanup(endpoint: audio.endpoint, key: "separate")
        let client = try XCTUnwrap(AICleanup.forTurn(settings, transcription: audio, separate: secondary))
        XCTAssertEqual(try client.request(text: "Hi", settings: settings).value(forHTTPHeaderField: "Authorization"),
                       "Bearer separate")
        for endpoint in ["https://api.openai.com/v2", "https://other.test/v1", "http://remote.test", ""] {
            settings.cleanupEndpoint = endpoint
            XCTAssertNil(AICleanup.forTurn(settings, transcription: audio, separate: secondary))
        }
        settings.cleanupEndpoint = "http://127.0.0.1:9010/v1"
        settings.cleanupModel = "local"
        let local = try XCTUnwrap(AICleanup.forTurn(settings, transcription: audio, separate: secondary))
        let request = try local.request(text: "test", settings: settings)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("reasoning_effort"))
        for mode in [CleanupMode.off, .instant] {
            settings.cleanup = mode
            XCTAssertNil(AICleanup.forTurn(settings, transcription: audio, separate: secondary))
        }
    }

    func testValidationAndRedactedErrors() throws {
        let full = try Endpoint.cleanup(" https://API.CEREBRAS.AI/v1/chat/completions/ ")
        XCTAssertEqual(full.base, AICleanup.cerebras)
        XCTAssertThrowsError(try Endpoint.cleanup("https://example.net?api_key=bad"))
        XCTAssertThrowsError(try AICleanup(endpoint: full, key: " \t"))
        XCTAssertThrowsError(try AICleanup(endpoint: full, key: "invalid\nkey"))
        XCTAssertThrowsError(try AICleanup.validatedModel(" "))
        XCTAssertThrowsError(try AICleanup.validatedModel("first\nsecond"))
        let failure = OpenAI.failure(code: 401, detail: ["message": "fixture-secret"], cleanup: true)
        XCTAssertTrue(failure.localizedDescription.contains("Cleanup"))
        XCTAssertFalse(failure.localizedDescription.contains("fixture-secret"))
    }

    func testReasoningAndIncompleteAnswersNeverReachDelivery() throws {
        func result(_ text: String, reason: String = "stop") throws -> String {
            try AICleanup.result(["choices": [["finish_reason": reason,
                                              "message": ["reasoning": "internal", "content": text]]]], for: "A and B")
        }
        XCTAssertEqual(try result(" A &amp; B "), "A & B")
        XCTAssertEqual(try result(""), "")
        XCTAssertThrowsError(try result("half", reason: "length"))
        XCTAssertThrowsError(try result("<think>not output</think>"))
        XCTAssertThrowsError(try result("<transcript>wrong</transcript>"))
        XCTAssertThrowsError(try AICleanup.result(["choices": [["message": ["reasoning": "no content"]]]], for: "test"))
    }
}
