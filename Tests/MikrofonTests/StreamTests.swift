import XCTest
import Network
import AVFoundation
@testable import Mikrofon

/// Runs a real, loopback-only WebSocket server. No microphone, account or
/// external network is needed, and all test frames contain synthetic bytes.
private final class Peer {
    let listener: NWListener
    private let queue = DispatchQueue(label: "Mikrofon.loopback")
    private var clients = [NWConnection]()
    private var index = 0
    var handler: ((NWConnection, [String: Any], Int) -> Void)?

    init() throws {
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        config.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: config)
    }

    func run() async throws -> SessionOptions {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: self.listener.port!.rawValue)
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                self.index += 1
                self.clients.append(conn)
                conn.start(queue: self.queue)
                self.read(conn, self.index)
            }
            listener.start(queue: queue)
        }
        var settings = Preferences()
        settings.connection.endpoint = "http://127.0.0.1:\(port)/v1"
        return try SessionOptions(settings, key: "")
    }

    private func read(_ conn: NWConnection, _ num: Int) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard error == nil, let self, let data,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.handler?(conn, object, num)
            self.read(conn, num)
        }
    }

    static func send(_ conn: NWConnection, _ object: [String: String]) {
        let context = NWConnection.ContentContext(identifier: "response", metadata: [
            NWProtocolWebSocket.Metadata(opcode: .text)
        ])
        let data = try! JSONSerialization.data(withJSONObject: object)
        conn.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func after(milliseconds: Int, _ action: @escaping () -> Void) {
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: DispatchWorkItem(block: action))
    }

    func stop() {
        queue.sync { handler = nil; clients.forEach { $0.cancel() }; listener.cancel() }
    }
}

@MainActor final class StreamTests: XCTestCase {
    private let finalType = "conversation.item.input_audio_transcription.completed"

    func testPipelinedAudioOverlapsSetupButCommitWaitsForAcknowledgement() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let stream = Transcriber(pipelineAudio: { _ in true })
        defer { stream.cancel() }
        let done = expectation(description: "Received one final result")
        let input = Data((0..<(55 * DictationPCM.packetBytes)).map { UInt8($0 % 251) })
        let final = finalType
        var sentUpdate = false
        var packets = Data()
        var sizes = [Int]()
        var acknowledged = false
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": sentUpdate = true
            case "input_audio_buffer.append":
                XCTAssertTrue(sentUpdate)
                let packet = Data(base64Encoded: event["audio"] as! String)!
                sizes.append(packet.count)
                packets.append(packet)
                if packets.count == input.count {
                    // Withhold the acknowledgement until all the queued audio
                    // is in. An early commit would be observed during this gap.
                    peer.after(milliseconds: 40) {
                        acknowledged = true
                        Peer.send(conn, ["type": "session.updated"])
                    }
                }
            case "input_audio_buffer.commit":
                XCTAssertTrue(acknowledged)
                // Four full seconds of backlog, then the usual 200 ms cap.
                XCTAssertEqual(sizes, [48_000, 48_000, 48_000, 48_000, 9_600, 9_600])
                XCTAssertEqual(packets, input)
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "one"])
                Peer.send(conn, ["type": final, "item_id": "one", "transcript": "Complete"])
            default: XCTFail("Unexpected message")
            }
        }
        stream.begin(options) { result in
            XCTAssertEqual(try? result.get(), "Complete")
            done.fulfill()
        }
        for offset in stride(from: 0, to: input.count, by: DictationPCM.packetBytes) {
            stream.append(input[offset..<(offset + DictationPCM.packetBytes)])
        }
        stream.finish()
        await fulfillment(of: [done], timeout: 3)
    }

    func testCustomProviderWaitsForSetupBeforeAudio() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let stream = Transcriber()
        defer { stream.cancel() }
        var acknowledged = false
        let sent = expectation(description: "Custom provider keeps 200 ms appends")
        sent.expectedFulfillmentCount = 5
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update":
                peer.after(milliseconds: 40) {
                    acknowledged = true
                    Peer.send(conn, ["type": "session.updated"])
                }
            case "input_audio_buffer.append":
                XCTAssertTrue(acknowledged)
                XCTAssertEqual(Data(base64Encoded: event["audio"] as! String)?.count, 9_600)
                sent.fulfill()
            default: XCTFail("Unexpected message")
            }
        }
        stream.begin(options) { _ in XCTFail("No final expected") }
        stream.append(Data(repeating: 42, count: DictationPCM.bytesPerSecond))
        await fulfillment(of: [sent], timeout: 3)
    }

    func testBacklogIsNotReplayedAfterCommit() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let stream = Transcriber(pipelineAudio: { _ in true })
        defer { stream.cancel() }
        let committed = expectation(description: "Dropped after commit")
        let failed = expectation(description: "Ended without reconnecting")
        peer.handler = { conn, event, attempt in
            XCTAssertEqual(attempt, 1)
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.commit":
                committed.fulfill()
                conn.forceCancel()
            default: break
            }
        }
        stream.begin(options) { result in
            if case .success = result { XCTFail("Expected disconnect") }
            failed.fulfill()
        }
        stream.append(Data(repeating: 42, count: 2 * DictationPCM.bytesPerSecond))
        stream.finish()
        await fulfillment(of: [committed, failed], timeout: 3, enforceOrder: true)
    }

    func testShortLastCaptureFlushesBeforeCommit() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let stream = Transcriber()
        defer { stream.cancel() }
        let ready = expectation(description: "Session ready")
        let sent = expectation(description: "One network packet while recording")
        let done = expectation(description: "Final after tail packet")
        let final = finalType
        let frame = Data(repeating: 5, count: DictationPCM.captureBytes)
        let tail = Data(repeating: 93, count: DictationPCM.captureBytes)
        var packets = [Data]()
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                packets.append(Data(base64Encoded: event["audio"] as! String)!)
                if packets.count == 1 { sent.fulfill() }
            case "input_audio_buffer.commit":
                XCTAssertEqual(packets, [frame + frame + frame + frame, tail])
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "one"])
                Peer.send(conn, ["type": final, "item_id": "one", "transcript": "Ready"])
            default: XCTFail("Unexpected message")
            }
        }
        stream.onReady = { ready.fulfill() }
        stream.begin(options) { result in
            XCTAssertEqual(try? result.get(), "Ready")
            done.fulfill()
        }
        await fulfillment(of: [ready], timeout: 3)
        for _ in 0..<4 { stream.append(frame) }
        await fulfillment(of: [sent], timeout: 3)
        stream.append(tail)
        stream.finish()
        stream.append(frame) // A callback from after key-up must not reach the wire.
        stream.finish()
        await fulfillment(of: [done], timeout: 3)
    }

    func testStopDuringHandshakeAndTwoTurns() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        var packets = Data()
        var turn = 0
        let input = Data((0..<24100).map { UInt8($0 % 251) })
        let final = finalType
        peer.handler = { conn, event, connections in
            XCTAssertEqual(connections, 1)
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                packets.append(Data(base64Encoded: event["audio"] as! String)!)
            case "input_audio_buffer.commit":
                turn += 1
                XCTAssertEqual(packets.count, input.count)
                XCTAssertTrue(packets == input)
                packets.removeAll()
                let id = "item-\(turn)"
                // Deliberately deliver irrelevant and reordered final events.
                Peer.send(conn, ["type": final, "item_id": "other", "transcript": "stale"])
                if turn == 1 { Peer.send(conn, ["type": final, "item_id": id, "transcript": "first"]) }
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": id])
                if turn == 2 { Peer.send(conn, ["type": final, "item_id": id, "transcript": "second"]) }
            default: XCTFail("Unexpected client message")
            }
        }
        let stream = Transcriber()
        defer { stream.cancel() }
        for expected in ["first", "second"] {
            let done = expectation(description: "Final matches this commit")
            stream.begin(options) { result in
                XCTAssertEqual(try? result.get(), expected)
                done.fulfill()
            }
            stream.append(input.prefix(600))
            stream.append(input.dropFirst(600))
            stream.finish()
            stream.finish()
            await fulfillment(of: [done], timeout: 3)
        }
    }

    func testWarmTurnsKeepLocalEditsAndReconnectForTransmittedHints() async throws {
        let peer = try Peer()
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        // A full second reaches the packet policy even when reusing a ready socket.
        var packetOptions: SessionOptions?
        let stream = Transcriber(pipelineAudio: { packetOptions = $0; return false })
        let input = Data((0..<DictationPCM.bytesPerSecond).map { UInt8($0 % 251) })
        let final = finalType
        var packets = Data()
        var updates = [NSDictionary]()
        var commits = 0
        var expectedUpdates = [NSDictionary]()
        var turns = 0
        defer {
            stream.cancel()
            peer.stop()
            XCTAssertEqual(updates.count, expectedUpdates.count)
            for (sent, expected) in zip(updates, expectedUpdates) { XCTAssertEqual(sent, expected) }
            XCTAssertEqual(commits, turns)
        }
        peer.handler = { conn, event, attempt in
            switch event["type"] as? String {
            case "session.update":
                updates.append(event as NSDictionary)
                XCTAssertEqual(attempt, updates.count)
                Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                packets.append(Data(base64Encoded: event["audio"] as! String)!)
            case "input_audio_buffer.commit":
                XCTAssertEqual(packets, input)
                packets.removeAll()
                commits += 1
                let id = String(commits)
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": id])
                Peer.send(conn, ["type": final, "item_id": id, "transcript": "um, check alias"])
            default: XCTFail("Unexpected message")
            }
        }

        func turn(_ output: String, prepare: Bool, reconnect: Bool) async throws {
            let options = try SessionOptions(prefs, key: "")
            let json = try OpenAI.sessionUpdate(options)
            let update = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
            if reconnect { expectedUpdates.append(update) }
            else { XCTAssertEqual(update, expectedUpdates.last) }
            if prepare && reconnect {
                let ready = expectation(description: "New settings prepared before begin")
                stream.onReady = { ready.fulfill() }
                stream.prepare(options)
                await fulfillment(of: [ready], timeout: 3)
                stream.onReady = nil
            } else if prepare { stream.prepare(options) }
            packetOptions = nil
            let done = expectation(description: output)
            var raw: String?
            stream.begin(options) { result in
                raw = try? result.get()
                done.fulfill()
            }
            stream.append(input)
            stream.finish()
            stream.finish()
            await fulfillment(of: [done], timeout: 3)
            turns += 1
            XCTAssertEqual(packetOptions, options)
            let vocabulary = await Vocabulary.prepared(prefs.dictionary)
            let text = TextProcessing.finish(try XCTUnwrap(raw), cleanup: prefs.cleanup,
                                             vocabulary: try XCTUnwrap(vocabulary))
            XCTAssertEqual(text, output)
        }

        prefs.connection.model = "gpt-realtime-whisper"
        prefs.dictionary = "alias -> One"
        try await turn("Check One", prepare: true, reconnect: true)
        prefs.dictionary = "alias -> Two"
        try await turn("Check Two", prepare: true, reconnect: false)
        prefs.connection.context = "Updated context"
        try await turn("Check Two", prepare: false, reconnect: false)
        prefs.cleanup = .off
        try await turn("um, check Two", prepare: true, reconnect: false)
        prefs.connection.model = "gpt-4o-transcribe"
        try await turn("um, check Two", prepare: false, reconnect: true)
        prefs.dictionary = "alias -> Three"
        try await turn("um, check Three", prepare: false, reconnect: false)
        prefs.cleanup = .instant
        try await turn("Check Three", prepare: true, reconnect: true)

        prefs.connection.model = Transport.realtime.defaultModel
        let prefix = (1..<100_000).map { "alias\($0) -> Term\($0 % 100)" }.joined(separator: "\n")
        prefs.dictionary = prefix + "\nalias -> Four"
        try await turn("Check Four", prepare: true, reconnect: true)
        prefs.dictionary = prefix + "\nalias -> Five"
        try await turn("Check Five", prepare: false, reconnect: false)
        prefs.dictionary = "alias -> Six"
        try await turn("Check Six", prepare: true, reconnect: true)
        prefs.dictionary = "alias -> Seven"
        try await turn("Check Seven", prepare: false, reconnect: true)
    }

    func testLocalEditsKeepPendingHandshakeUntilCancellation() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        prefs.connection.model = "gpt-realtime-whisper"
        let stream = Transcriber()
        defer { stream.cancel() }
        let pending = expectation(description: "Waiting for acknowledgement")
        let committed = expectation(description: "Stopped turn committed once")
        let fresh = expectation(description: "New socket after cancellation")
        var first: NWConnection?
        peer.handler = { conn, event, attempt in
            switch event["type"] as? String {
            case "session.update" where attempt == 1:
                first = conn
                pending.fulfill()
            case "session.update":
                XCTAssertEqual(attempt, 2)
                fresh.fulfill()
            case "input_audio_buffer.append": XCTAssertEqual(attempt, 1)
            case "input_audio_buffer.commit":
                XCTAssertEqual(attempt, 1)
                committed.fulfill()
            default: XCTFail("Unexpected message")
            }
        }
        stream.prepare(try SessionOptions(prefs, key: ""))
        await fulfillment(of: [pending], timeout: 3)
        prefs.dictionary = "alias -> Edited"
        stream.prepare(try SessionOptions(prefs, key: ""))
        prefs.connection.context = "Another local edit"
        let options = try SessionOptions(prefs, key: "")
        stream.begin(options) { _ in XCTFail("Cancelled turn delivered") }
        stream.append(Data(repeating: 42, count: 5760))
        stream.finish()
        // Make the handshake take longer than the entire recording without sleeping.
        Peer.send(try XCTUnwrap(first), ["type": "session.updated"])
        await fulfillment(of: [committed], timeout: 3)
        stream.cancel()
        stream.prepare(options)
        await fulfillment(of: [fresh], timeout: 3)
    }

    func testPartialBeforeKeyUpAndPrewarm() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let final = finalType
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.delta",
                                 "delta": "draft", "item_id": "speech"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "speech"])
                Peer.send(conn, ["type": final, "item_id": "speech", "transcript": "corrected"])
            default: break
            }
        }
        let stream = Transcriber()
        defer { stream.cancel() }
        let connected = expectation(description: "Authenticated before dictating")
        stream.onReady = { connected.fulfill() }
        stream.prepare(options)
        await fulfillment(of: [connected], timeout: 3)
        stream.onReady = nil
        let partial = expectation(description: "Draft while key is down")
        let done = expectation(description: "Corrected completion")
        var finished = false
        stream.onPartial = { value in
            XCTAssertFalse(finished)
            XCTAssertEqual(value, "draft")
            partial.fulfill()
        }
        stream.begin(options) { result in
            XCTAssertEqual(try? result.get(), "corrected")
            XCTAssertTrue(finished)
            done.fulfill()
        }
        stream.append(Data(repeating: 5, count: 6000))
        await fulfillment(of: [partial], timeout: 3)
        finished = true
        stream.finish()
        await fulfillment(of: [done], timeout: 3)
    }

    private func warmThenEditDictionary(_ stream: Transcriber, connection: Connection) async throws -> SessionOptions {
        var prefs = Preferences()
        prefs.connection = connection
        prefs.connection.model = "gpt-4o-transcribe"
        let ready = expectation(description: "Ready before local edit")
        stream.onReady = { ready.fulfill() }
        stream.prepare(try SessionOptions(prefs, key: ""))
        await fulfillment(of: [ready], timeout: 3)
        stream.onReady = nil
        prefs.dictionary = "alias -> Updated"
        return try SessionOptions(prefs, key: "")
    }

    func testReconnectBeforeCommitReplaysBacklogAndFlushesTail() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let count = 2 * DictationPCM.bytesPerSecond + DictationPCM.captureBytes
        let full = Data((0..<count).map { UInt8($0 % 251) })
        var replay = Data()
        let dropped = expectation(description: "Original warm socket dropped during append")
        let final = finalType
        peer.handler = { conn, event, attempt in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                if attempt == 1 { dropped.fulfill(); conn.forceCancel(); return }
                XCTAssertEqual(attempt, 2)
                if replay.isEmpty {
                    Peer.send(conn, ["type": "conversation.item.input_audio_transcription.delta", "delta": "recovered"])
                }
                replay.append(Data(base64Encoded: event["audio"] as! String)!)
            case "input_audio_buffer.commit":
                XCTAssertEqual(attempt, 2)
                XCTAssertEqual(replay, full)
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "second"])
                Peer.send(conn, ["type": final, "item_id": "second", "transcript": "recovered"])
            default: break
            }
        }
        let stream = Transcriber(pipelineAudio: { _ in true })
        defer { stream.cancel() }
        let edited = try await warmThenEditDictionary(stream, connection: options.connection)
        let done = expectation(description: "One complete turn after connection loss")
        stream.onReady = { [weak stream] in
            stream?.onReady = nil
            stream?.append(full)
        }
        stream.onPartial = { [weak stream] _ in stream?.finish() }
        stream.begin(edited) { result in
            XCTAssertEqual(try? result.get(), "recovered")
            done.fulfill()
        }
        await fulfillment(of: [dropped, done], timeout: 4, enforceOrder: true)
    }

    func testReplayAfterStopKeepsOriginalDeadline() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let ready = expectation(description: "First socket ready")
        let committed = expectation(description: "Replay committed once")
        let stale = expectation(description: "Superseded timers wake after replay")
        stale.expectedFulfillmentCount = 3
        let done = expectation(description: "Original deadline expires")
        let audio = Data(repeating: 42, count: DictationPCM.bytesPerSecond * 30)
        var received = 0
        peer.handler = { conn, event, attempt in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                if attempt == 1 { conn.forceCancel(); return }
                XCTAssertEqual(attempt, 2)
                received += Data(base64Encoded: event["audio"] as! String)!.count
            case "input_audio_buffer.commit":
                XCTAssertEqual(attempt, 2)
                XCTAssertEqual(received, audio.count)
                committed.fulfill() // Stay silent until the test fires the timer.
            default: XCTFail("Unexpected message")
            }
        }

        var timers: [(end: SuspendingClock.Instant, wake: CheckedContinuation<Void, Never>)] = []
        let stream = Transcriber(sleepUntil: { end in
            try Task.checkCancellation()
            await withCheckedContinuation { timers.append((end, $0)) }
            if Task.isCancelled { stale.fulfill() }
        })
        defer {
            stream.cancel()
            for timer in timers { timer.wake.resume() }
        }
        stream.onReady = { ready.fulfill() }
        var callbacks = 0
        stream.begin(options) { result in
            callbacks += 1
            guard case .failure(let error) = result else { return XCTFail("Expected timeout") }
            XCTAssertTrue(error.localizedDescription.contains("timed out"))
            done.fulfill()
        }
        await fulfillment(of: [ready], timeout: 3)
        stream.onReady = nil
        stream.append(audio)
        let stop = SuspendingClock.now
        stream.finish()
        let stopped = SuspendingClock.now
        await fulfillment(of: [committed], timeout: 3)

        // Initial handshake, key-up, replay handshake, then the same key-up deadline.
        XCTAssertEqual(timers.count, 4)
        guard timers.count == 4 else { return }
        XCTAssertGreaterThanOrEqual(timers[1].end, stop + .seconds(20))
        XCTAssertLessThanOrEqual(timers[1].end, stopped + .seconds(20))
        XCTAssertGreaterThanOrEqual(timers[2].end, stop + .seconds(12))
        XCTAssertLessThanOrEqual(timers[2].end, SuspendingClock.now + .seconds(12))
        XCTAssertEqual(timers[3].end, timers[1].end)
        // Simulate cancelled sleeps returning normally while the turn is still active.
        while timers.count > 1 { timers.removeFirst().wake.resume() }
        await fulfillment(of: [stale], timeout: 3)
        XCTAssertEqual(callbacks, 0)
        timers.removeLast().wake.resume()
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(callbacks, 1)
    }

    func testDropAfterCommitDoesNotReplay() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let committed = expectation(description: "Peer receives one commit")
        let done = expectation(description: "Lost committed turn fails once")
        peer.handler = { conn, event, attempt in
            XCTAssertEqual(attempt, 1)
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.commit":
                committed.fulfill()
                conn.forceCancel()
            default: break
            }
        }
        let stream = Transcriber()
        defer { stream.cancel() }
        let edited = try await warmThenEditDictionary(stream, connection: options.connection)
        stream.begin(edited) { result in
            if case .success = result { XCTFail("Expected a connection error") }
            done.fulfill()
        }
        stream.append(Data(repeating: 42, count: 7680))
        stream.finish()
        await fulfillment(of: [committed, done], timeout: 3, enforceOrder: true)
    }

    func testCancelThenReject() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        peer.handler = { conn, event, _ in
            if event["type"] as? String == "session.update" { Peer.send(conn, ["type": "error"]) }
        }
        let stream = Transcriber()
        defer { stream.cancel() }
        stream.begin(options) { _ in XCTFail("Unexpected delivery after cancellation") }
        stream.cancel()
        let failed = expectation(description: "Provider errors end the turn")
        stream.begin(options) { result in
            if case .success = result { XCTFail("Expected error") }
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 3)
    }
}

@MainActor final class OverlapTests: XCTestCase {
    func testCleanupMatchesConfirmedText() async throws {
        let early = CleanupStart { $0.uppercased() }
        early.append("Hello")
        early.append(" world")
        early.start()
        let job = try XCTUnwrap(early.matchingJob(for: "Hello world "))
        let result = try await job.value
        XCTAssertEqual(result, "HELLO WORLD")
    }

    func testRejectChangedText() async {
        let early = CleanupStart { $0.uppercased() }
        early.append("Send it on Thursday")
        early.start()
        XCTAssertNil(early.matchingJob(for: "Send it on Thursday no wait Friday"))
        XCTAssertNil(early.matchingJob(for: "Send it on Thursday"))
        early.start()
        XCTAssertNil(early.matchingJob(for: ""))
    }
}


private final class FakeMic: AudioInput {
    var authorization: AVAuthorizationStatus { .authorized }
    private(set) var running = false
    private(set) var sample: ((Data, Double) -> Void)?
    private(set) var requestedInput: String?
    func start(preferredUID: String?, output: @escaping (Data, Double) -> Void, failure: @escaping (Error) -> Void) {
        requestedInput = preferredUID
        running = true
        sample = output
    }
    func stop(_ done: @escaping () -> Void) {
        running = false
        done()
    }
}

@MainActor final class DictationCleanupTests: XCTestCase {
    private let raw = "Um, send  git hub to José."
    private let vocabulary = Vocabulary("git hub → GitHub\nGitHub → recursive")

    func testOnlySelectedTextGetsOneDictionaryPass() async {
        for reply in ["José uses git hub.", "", nil] {
            let controller = Dictation(settings: Preferences(), mic: FakeMic())
            var requests = [String](), matches = [String]()
            let result = await controller.finishAI(raw, pending: nil, applyDictionary: { text in
                matches.append(text)
                return self.vocabulary.apply(to: text)
            }) { input in
                XCTAssertTrue(matches.isEmpty)
                requests.append(input)
                guard let reply else { throw AppError.message("Unavailable") }
                return reply
            }
            let selected = reply ?? "Send git hub to José."
            XCTAssertEqual(requests, [raw])
            XCTAssertEqual(matches, [selected])
            XCTAssertEqual(result?.text, selected.replacingOccurrences(of: "git hub", with: "GitHub"))
            XCTAssertEqual(result?.usedAI, reply != nil)
        }
    }

    func testEmptyAndFillerOnlyFinalSkipCleanup() async {
        let controller = Dictation(settings: Preferences(), mic: FakeMic())
        for input in ["", " \t\n", "um, uh, erm..."] {
            let result = await controller.finishAI(input, pending: nil, applyDictionary: { _ in
                XCTFail("Unexpected dictionary pass"); return ""
            }) { _ in XCTFail("Unexpected request"); return "" }
            XCTAssertEqual(result?.text, "")
            XCTAssertEqual(controller.phase, .idle)
        }
    }

    func testProvisionalCleanupIsReusedOnlyOnMatchAndNeverRetriedOnFailure() async {
        for draft in [raw, "Different draft"] {
            for fail in [false, true] {
                let controller = Dictation(settings: Preferences(), mic: FakeMic())
                let early = CleanupStart { _ in
                    if fail { throw AppError.message("Unavailable") }
                    return "Provisional git hub."
                }
                early.append(draft)
                early.start()
                var requests = [String]()
                let result = await controller.finishAI(raw, pending: early.matchingJob(for: raw),
                                                       applyDictionary: vocabulary.apply) { input in
                    requests.append(input)
                    return "Confirmed git hub."
                }
                XCTAssertEqual(requests, draft == raw ? [] : [raw])
                let expected = fail ? "Send GitHub to José." : "Provisional GitHub."
                XCTAssertEqual(result?.text, draft == raw ? expected : "Confirmed GitHub.")
            }
        }
    }

    func testCancellationDiscardsBothLateSuccessAndFallbackBeforeMatching() async throws {
        for fail in [false, true] {
            let controller = Dictation(settings: Preferences(), mic: FakeMic())
            let waiting = expectation(description: "Cleanup pending")
            var resume: CheckedContinuation<Void, Never>?
            let task = Task {
                await controller.finishAI(raw, pending: nil, applyDictionary: { _ in
                    XCTFail("Cancelled turn matched dictionary"); return ""
                }) { _ in
                    await withCheckedContinuation { resume = $0; waiting.fulfill() }
                    if fail { throw CancellationError() }
                    return "Late git hub."
                }
            }
            await fulfillment(of: [waiting], timeout: 2)
            task.cancel()
            try XCTUnwrap(resume).resume()
            let result = await task.value
            XCTAssertNil(result)
        }
    }
}

@MainActor final class PipelineTests: XCTestCase {
    func testCancelDuringMatcherWaitCannotDeliverIntoNextTurn() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        prefs.useClipdeck = true
        let prefix = (1...100).map { "term\($0)" }.joined(separator: "\n")
        prefs.dictionary = prefix + "\nalias → Recording"
        peer.handler = { conn, event, attempt in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "item"])
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.completed",
                                 "item_id": "item", "transcript": "turn \(attempt) alias"])
            default: break
            }
        }
        let mic = FakeMic()
        let waiting = expectation(description: "First final awaits its matcher")
        let inserted = expectation(description: "Replacement turn inserted")
        var resume: CheckedContinuation<Void, Never>?
        var sent = [String](), pinned = [String]()
        let controller = Dictation(settings: prefs, mic: mic, prepareVocabulary: { source in
            if resume == nil {
                await withCheckedContinuation { resume = $0; waiting.fulfill() }
                XCTAssertTrue(Task.isCancelled)
            }
            return await Vocabulary.prepared(source)
        }, pin: { pinned.append($0.text); return .saved }, captureFocus: { Task { nil } },
            sendOutput: { text, _ in sent.append(text); return .inserted })
        defer { controller.suspend() }
        controller.onPhase = { if $0 == .inserted { inserted.fulfill() } }
        let audio = Data(repeating: 7, count: 5760)
        controller.toggle()
        mic.sample?(audio, 0.08)
        controller.stop()
        await fulfillment(of: [waiting], timeout: 3)
        let cancelled = try XCTUnwrap(controller.delivery)
        controller.cancel()
        controller.toggle()
        try XCTUnwrap(resume).resume()
        await cancelled.value
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertTrue(sent.isEmpty && pinned.isEmpty)

        // Evict the recording snapshot with previews that have identical provider hints.
        _ = await Vocabulary.prepared(prefix + "\nalias → Preview1")
        _ = await Vocabulary.prepared(prefix + "\nalias → Preview2")
        mic.sample?(audio, 0.08)
        controller.stop()
        await fulfillment(of: [inserted], timeout: 3)
        await controller.delivery?.value
        XCTAssertEqual(sent, ["turn 2 Recording"])
        XCTAssertEqual(pinned, sent)
    }

    func testDictationFromInputToDelivery() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        let options = try await peer.run()
        let sent = expectation(description: "Audio reaches the provider while still recording")
        let delivered = expectation(description: "Only cleaned final text is sent")
        let mic = FakeMic()
        var prefs = Preferences()
        prefs.connection = options.connection
        prefs.dictionary = "git hub → GitHub"
        prefs.microphoneUID = "local-usb-test"
        let controller = Dictation(settings: prefs, mic: mic, captureFocus: { Task { nil } },
                                   sendOutput: { text, target in
            XCTAssertNil(target)
            XCTAssertEqual(text, "Can you check GitHub?")
            delivered.fulfill()
            return .inserted
        })
        var phases = [Phase]()
        controller.onPhase = { phases.append($0) }
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                sent.fulfill()
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.delta", "delta": "provisional"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "item"])
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.completed",
                                 "item_id": "item", "transcript": "Um, can you, uh, check git hub?"])
            default: break
            }
        }
        controller.toggle()
        XCTAssertTrue(mic.running)
        XCTAssertEqual(mic.requestedInput, "local-usb-test")
        mic.sample?(Data(repeating: 10, count: 5760), 0.08)
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(controller.phase, .recording)
        controller.toggle()
        XCTAssertFalse(mic.running)
        await fulfillment(of: [delivered], timeout: 3)
        XCTAssertEqual(phases, [.recording, .transcribing, .inserted])
        XCTAssertFalse(controller.detail.contains("GitHub"))
        controller.suspend()
    }

    func testClipdeckReceivesTheFinishedTurnEvenWhenFocusChanges() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        prefs.useClipdeck = true
        prefs.cleanup = .ai // Missing secondary key must use Instant.
        prefs.dictionary = "git hub → GitHub"
        prefs.overlapCleanup = true
        let mic = FakeMic()
        var saved = [DictationRecord]()
        let done = expectation(description: "Clipdeck confirms the pin")
        let controller = Dictation(settings: prefs, mic: mic,
            pin: { saved.append($0); return .saved },
            captureFocus: { Task { nil } },
            sendOutput: { text, target in
                XCTAssertNil(target)
                XCTAssertEqual(text, "Please open GitHub.")
                return .skipped
            })
        controller.showUndelivered = { _ in XCTFail("Already archived") }
        controller.onPhase = { if $0 == .saved { done.fulfill() } }
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.append":
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.delta", "delta": "Draft"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "turn"])
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.completed",
                                 "item_id": "turn", "transcript": "Um, please open git hub."])
            default: break
            }
        }
        controller.toggle()
        mic.sample?(Data(repeating: 7, count: 5760), 0.08)
        controller.stop()
        await fulfillment(of: [done], timeout: 3)
        XCTAssertEqual(saved.map(\.text), ["Please open GitHub."])
        XCTAssertEqual(controller.lastPin, .saved)
        XCTAssertTrue(controller.detail.contains("Instant"))
        XCTAssertFalse(controller.detail.contains("GitHub"))
        controller.suspend()
    }

    func testConfirmedInsertionDoesNotWaitForClipdeck() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        prefs.useClipdeck = true
        let mic = FakeMic()
        let inserted = expectation(description: "Insertion confirmed")
        let pending = expectation(description: "Pin is pending")
        var finish: CheckedContinuation<Clipdeck.Result, Never>?
        let controller = Dictation(settings: prefs, mic: mic, pin: { item in
            XCTAssertEqual(item.text, "Final")
            return await withCheckedContinuation { finish = $0; pending.fulfill() }
        }, captureFocus: { Task { nil } }, sendOutput: { _, _ in .inserted })
        controller.onPhase = { if $0 == .inserted { inserted.fulfill() } }
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "turn"])
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.completed",
                                 "item_id": "turn", "transcript": "Final"])
            default: break
            }
        }
        controller.toggle()
        mic.sample?(Data(repeating: 7, count: 5760), 0.08)
        controller.stop()
        await fulfillment(of: [inserted, pending], timeout: 2)
        XCTAssertEqual(controller.phase, .inserted)
        XCTAssertFalse(controller.phase.busy)
        finish?.resume(returning: .saved)
        controller.suspend()
    }

    func testUnavailablePinboardShowsOneOffRecoveryWithoutAFalseSuccess() async throws {
        let peer = try Peer()
        defer { peer.stop() }
        var prefs = Preferences()
        prefs.connection = try await peer.run().connection
        prefs.useClipdeck = true
        let mic = FakeMic()
        let shown = expectation(description: "Recovery view")
        let controller = Dictation(settings: prefs, mic: mic, pin: { _ in .paused },
            captureFocus: { Task { nil } }, sendOutput: { _, _ in .unconfirmed })
        controller.showUndelivered = {
            XCTAssertEqual($0, "Final")
            shown.fulfill()
        }
        peer.handler = { conn, event, _ in
            switch event["type"] as? String {
            case "session.update": Peer.send(conn, ["type": "session.updated"])
            case "input_audio_buffer.commit":
                Peer.send(conn, ["type": "input_audio_buffer.committed", "item_id": "turn"])
                Peer.send(conn, ["type": "conversation.item.input_audio_transcription.completed",
                                 "item_id": "turn", "transcript": "Final"])
            default: break
            }
        }
        controller.toggle()
        mic.sample?(Data(repeating: 7, count: 5760), 0.08)
        controller.stop()
        await fulfillment(of: [shown], timeout: 2)
        XCTAssertEqual(controller.phase, .issue)
        XCTAssertFalse(controller.detail.contains("Final"))
        XCTAssertEqual(controller.lastPin, .paused)
        controller.suspend()
    }

    func testNoOutputForSilenceOrCancel() async throws {
        var prefs = Preferences()
        prefs.connection.endpoint = "http://localhost:12000/v1"
        prefs.connection.transport = .upload
        prefs.connection.model = "local"
        prefs.useClipdeck = true
        let mic = FakeMic()
        let controller = Dictation(settings: prefs, mic: mic,
                                    pin: { _ in XCTFail("Unexpected pin"); return .failed }, captureFocus: { Task { nil } },
                                    sendOutput: { _, _ in XCTFail("Unexpected delivery"); return .inserted })
        controller.toggle()
        mic.sample?(Data(repeating: 0, count: 8000), 0)
        controller.toggle()
        XCTAssertEqual(controller.phase, .empty)
        controller.toggle()
        XCTAssertEqual(controller.phase, .recording)
        mic.sample?(Data(repeating: 3, count: 8000), 0.5)
        controller.cancel()
        XCTAssertFalse(mic.running)
        XCTAssertEqual(controller.phase, .cancelled)
        mic.sample?(Data(repeating: 4, count: 8000), 0.5)
        XCTAssertEqual(controller.phase, .cancelled)
    }
}
