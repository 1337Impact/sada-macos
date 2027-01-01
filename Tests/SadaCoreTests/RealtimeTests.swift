import XCTest

@testable import SadaCore

final class RealtimeTests: XCTestCase {
    func testRollingCaptionsAndFinalFlush() throws {
        var transcript = LiveTranscript()
        let prefix = "conversation.item.input_audio_transcription."
        func event(_ kind: String, _ id: String, _ words: String) throws -> Bool {
            try transcript.receive(
                ["type": prefix + kind, "item_id": id, "transcript": words, "delta": words], local: true)
        }
        let updated = ["type": "transcription_session.updated"]
        XCTAssertFalse(try transcript.receive(updated, local: true))
        XCTAssertFalse(try event("partial", "1", "one"))
        XCTAssertFalse(try event("partial", "1", "one more"))
        XCTAssertEqual(transcript.text, "one more")
        XCTAssertFalse(try event("delta", "1", "One"))
        XCTAssertFalse(try event("delta", "1", " more."))
        XCTAssertEqual(transcript.text, "One more.")
        XCTAssertFalse(try event("completed", "1", "One more."))
        XCTAssertFalse(try event("completed", "2", "Second."))
        XCTAssertFalse(try event("completed", "3", ""))
        XCTAssertTrue(try transcript.receive(updated, local: true))
        XCTAssertEqual(transcript.text, "One more. Second.")
    }

    func testOpenAIConfigurationAndFinal() throws {
        let provider = ProviderConfig(
            name: "OpenAI", baseURL: "https://api.openai.com/v1", format: .realtime, models: ["gpt-live-transcribe"])
        let request = try RealtimeClient.request(provider: provider, model: provider.models[0], key: "test")
        XCTAssertEqual(request.url?.absoluteString, "wss://api.openai.com/v1/realtime?intent=transcription")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test")
        let update = try RealtimeClient.update(local: false, model: provider.models[0], dictionary: [])
        XCTAssertTrue(update.contains("24000"))
        XCTAssertTrue(update.contains("gpt-live-transcribe"))
        var transcript = LiveTranscript()
        XCTAssertFalse(
            try transcript.receive(
                ["item_id": "a", "type": "conversation.item.input_audio_transcription.delta", "delta": "te"],
                local: false))
        XCTAssertFalse(try transcript.receive(["type": "input_audio_buffer.committed", "item_id": "a"], local: false))
        XCTAssertTrue(
            try transcript.receive(
                [
                    "item_id": "a", "type": "conversation.item.input_audio_transcription.completed",
                    "transcript": "Test.",
                ], local: false))
        XCTAssertEqual(transcript.text, "Test.")
        XCTAssertThrowsError(try transcript.receive(["type": "error"], local: false))
    }

    func testSelfHostedRealtime16kStream() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let file = env["SADA_TEST_WAV"], let token = env["ASR_API_TOKEN"],
            let baseURL = env["SADA_TEST_REALTIME16K_URL"], let model = env["SADA_TEST_REALTIME16K_MODEL"]
        else {
            throw XCTSkip("Requires a synthetic 16 kHz WAV and a self-hosted realtime server (see .env.example).")
        }
        let pcm = AudioRecorder.extractPCMData(fromWAV: try Data(contentsOf: URL(fileURLWithPath: file)))
        let provider = ProviderConfig(name: "Self-hosted", baseURL: baseURL, format: .realtime16k, models: [model])
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        let preview = expectation(description: "Preview before stop")
        preview.assertForOverFulfill = false
        let task = Task {
            try await RealtimeClient(session: .shared).stream(
                provider: provider, model: provider.models[0],
                key: token, dictionary: [], chunks: stream
            ) { text in
                if !text.isEmpty { preview.fulfill() }
            }
        }
        defer { task.cancel() }
        let sample = pcm + Data(repeating: 0, count: 32000) + pcm
        for i in stride(from: 0, to: sample.count, by: 3200) {
            continuation.yield(sample.subdata(in: i..<min(i + 3200, sample.count)))
            try await Task.sleep(for: .milliseconds(100))
        }
        await fulfillment(of: [preview], timeout: 2)
        continuation.finish()
        let result = try await task.value
        XCTAssertEqual(result.text.lowercased().components(separatedBy: "report").count, 3)
    }
}

extension RealtimeTests {
    func testGeminiLiveRoutingAndInputOnly() throws {
        let google = ProviderConfig(
            name: "Google", baseURL: GeminiClient.defaultBaseURL.absoluteString,
            format: .gemini, models: GeminiModelCatalog.presetModelIDs)
        XCTAssertTrue(google.usesRealtime("gemini-live-1"))
        XCTAssertFalse(google.usesRealtime("gemini-helium"))
        let request = try RealtimeClient.request(provider: google, model: "gemini-live-1", key: "test-key")
        XCTAssertEqual(request.url?.scheme, "wss")
        XCTAssertNil(request.url?.query)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
        var transcript = GeminiLiveTranscript()
        XCTAssertFalse(try transcript.receive(["serverContent": ["inputTranscription": ["text": "Hello"]]]))
        XCTAssertFalse(try transcript.receive(["serverContent": ["outputTranscription": ["text": "OK"]]]))
        XCTAssertTrue(
            try transcript.receive(["serverContent": ["inputTranscription": ["text": " there."], "turnComplete": true]])
        )
        XCTAssertEqual(transcript.text, "Hello there.")
        XCTAssertThrowsError(try transcript.receive(["error": ["code": 400]]))
    }

    func testTranscribeLiveReplacesDraftAndFinalizes() throws {
        let model = GeminiModelCatalog.transcribeLiveID
        var transcript = GeminiLiveTranscript(model: model)
        for draft in ["One", "One too", "One two"] {
            XCTAssertFalse(try transcript.receive(["serverContent": ["interimInputTranscription": ["text": draft]]]))
            XCTAssertEqual(transcript.text, draft)
        }
        XCTAssertFalse(try transcript.receive(["serverContent": ["inputTranscription": ["text": "One, two."]]]))
        XCTAssertTrue(try transcript.receive(["voiceActivity": ["type": "ACTIVITY_END"]]))
        XCTAssertEqual(transcript.text, "One, two.")
        let setup = try RealtimeClient.geminiSetup(model: model)
        XCTAssertTrue(setup.contains("TEXT"))
        XCTAssertFalse(setup.contains("systemInstruction"))
    }

    func testGeminiLiveSyntheticSpeech() async throws {
        try await verifySpeech(model: GeminiModelCatalog.liveID)
    }

    func testTranscribeLiveSyntheticSpeech() async throws {
        try await verifySpeech(model: GeminiModelCatalog.transcribeLiveID)
    }

    private func verifySpeech(model: String) async throws {
        guard let key = ProcessInfo.processInfo.environment["SADA_TEST_GEMINI_KEY"],
            let file = ProcessInfo.processInfo.environment["SADA_TEST_WAV"]
        else {
            throw XCTSkip("Requires an AI Studio test key and synthetic report request WAV.")
        }
        let google = ProviderConfig(
            name: "Google", baseURL: GeminiClient.defaultBaseURL.absoluteString,
            format: .gemini, models: [model])
        let pcm = AudioRecorder.extractPCMData(fromWAV: try Data(contentsOf: URL(fileURLWithPath: file)))
        let (audio, input) = AsyncStream<Data>.makeStream()
        let result = Task {
            try await RealtimeClient(session: .shared).stream(
                provider: google, model: model,
                key: key, dictionary: [], chunks: audio
            ) { _ in }
        }
        defer { result.cancel() }
        for i in stride(from: 0, to: pcm.count, by: 1600) {
            input.yield(pcm.subdata(in: i..<min(i + 1600, pcm.count)))
            try await Task.sleep(for: .milliseconds(50))
        }
        input.finish()
        let final = try await result.value
        XCTAssertTrue(final.text.lowercased().contains("report"))
        XCTAssertFalse(final.text.lowercased().contains("ok"))
        XCTAssertGreaterThan(final.usage.audioInput, 0, "Gemini Live reports audio tokens for pricing")
        XCTAssertNotNil(
            PriceCatalog(cacheURL: nil).price(for: model, provider: google)?
                .cost(usage: final.usage, seconds: Double(pcm.count) / 32_000))
    }
}
