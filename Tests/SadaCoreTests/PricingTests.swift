import XCTest

@testable import SadaCore

private final class PriceListProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let (status, headers, body) = Self.handler?(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class PricingTests: XCTestCase {
    private let google = ProviderConfig(
        name: "Google AI Studio", baseURL: GeminiClient.defaultBaseURL.absoluteString,
        format: .gemini, models: GeminiModelCatalog.presetModelIDs)

    private static let sampleList = #"""
        {
          "sample_spec": {"input_cost_per_token": 1},
          "gemini/gemini-live-1": {"litellm_provider": "gemini", "input_cost_per_token": 7.5e-07,
            "input_cost_per_audio_token": 3e-06, "output_cost_per_token": 4.5e-06, "output_cost_per_audio_token": 1.2e-05},
          "gemini/gemini-helium": {"litellm_provider": "gemini", "input_cost_per_token": 2e-06, "output_cost_per_token": 8e-06},
          "vertex_ai/gemini-helium": {"litellm_provider": "vertex_ai", "input_cost_per_token": 9e-06},
          "whisper-1": {"litellm_provider": "openai", "input_cost_per_second": 0.0001},
          "gpt-4o-transcribe": {"litellm_provider": "openai", "input_cost_per_token": 2.5e-06,
            "input_cost_per_audio_token": 6e-06, "output_cost_per_token": 1e-05},
          "groq/whisper-large-v3": {"litellm_provider": "groq", "input_cost_per_second": 3.083e-05},
          "anthropic/some-model": {"litellm_provider": "anthropic", "input_cost_per_token": 1e-06}
        }
        """#

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func mockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PriceListProtocol.self]
        return URLSession(configuration: config)
    }

    func testParseKeepsSupportedProvidersAndConvertsToPerMillion() throws {
        let prices = try PriceCatalog.parse(Data(Self.sampleList.utf8))
        XCTAssertEqual(
            Set(prices.keys),
            [
                "gemini/gemini-live-1", "gemini/gemini-helium", "whisper-1",
                "gpt-4o-transcribe", "groq/whisper-large-v3",
            ])
        let live = try XCTUnwrap(prices["gemini/gemini-live-1"])
        XCTAssertEqual(live.inputPerMillion!, 0.75, accuracy: 1e-9)
        XCTAssertEqual(live.audioInputPerMillion!, 3.0, accuracy: 1e-9)
        XCTAssertEqual(live.audioOutputPerMillion!, 12.0, accuracy: 1e-9)
        XCTAssertEqual(prices["whisper-1"]?.perSecond, 0.0001)
    }

    func testBuiltInHeliumUsesItsOwnRates() throws {
        let price = try XCTUnwrap(PriceCatalog(cacheURL: nil).price(for: "gemini-helium", provider: google))
        XCTAssertEqual(price.source, .builtIn)
        XCTAssertEqual(price.price.inputPerMillion, 1.50)
        XCTAssertEqual(price.price.outputPerMillion, 7.50)
    }

    func testEveryGooglePresetHasABuiltInPrice() {
        let catalog = PriceCatalog(cacheURL: nil)
        for model in GeminiModelCatalog.presetModelIDs {
            XCTAssertNotNil(catalog.price(for: model, provider: google), model)
        }
    }

    func testGeminiLiveCostSplitsModalities() throws {
        // Usage reported by gemini-live-1 for a 3-second synthetic dictation.
        let usage = GeminiLiveTranscript.usage(from: [
            "promptTokenCount": 162, "responseTokenCount": 15, "thoughtsTokenCount": 32,
            "promptTokensDetails": [["modality": "TEXT", "tokenCount": 89], ["modality": "AUDIO", "tokenCount": 73]],
            "responseTokensDetails": [["modality": "AUDIO", "tokenCount": 15]],
        ])
        XCTAssertEqual(usage, TokenUsage(textInput: 89, audioInput: 73, textOutput: 0, audioOutput: 15, thoughts: 32))
        let price = try XCTUnwrap(PriceCatalog(cacheURL: nil).price(for: GeminiModelCatalog.liveID, provider: google))
        // 89×0.75 + 73×3.00 + 15×12.00 + 32×4.50 (thinking at the output rate) per 1M tokens.
        XCTAssertEqual(price.cost(usage: usage, seconds: 3)!, 0.00060975, accuracy: 1e-10)
    }

    func testGeminiLiveTranscriptCapturesUsageBeforeFinishing() throws {
        var transcript = GeminiLiveTranscript(model: GeminiModelCatalog.transcribeLiveID)
        XCTAssertFalse(
            try transcript.receive([
                "usageMetadata": [
                    "promptTokenCount": 75, "responseTokenCount": 12,
                    "promptTokensDetails": [["modality": "AUDIO", "tokenCount": 75]],
                    "responseTokensDetails": [["modality": "TEXT", "tokenCount": 12]],
                ],
                "serverContent": ["inputTranscription": ["text": "Send the report."]],
            ]))
        XCTAssertTrue(try transcript.receive(["voiceActivity": ["type": "ACTIVITY_END"]]))
        XCTAssertEqual(transcript.text, "Send the report.")
        XCTAssertEqual(transcript.usage, TokenUsage(audioInput: 75, textOutput: 12))
    }

    func testOpenAIRealtimeUsageIsSummedPerUtterance() throws {
        var transcript = LiveTranscript()
        let prefix = "conversation.item.input_audio_transcription."
        _ = try transcript.receive(["type": "input_audio_buffer.committed", "item_id": "a"], local: false)
        let done = try transcript.receive(
            [
                "type": prefix + "completed", "item_id": "a", "transcript": "Hi.",
                "usage": [
                    "type": "tokens", "input_tokens": 30, "output_tokens": 4,
                    "input_token_details": ["text_tokens": 5, "audio_tokens": 25],
                ],
            ], local: false)
        XCTAssertTrue(done)
        XCTAssertEqual(transcript.usage, TokenUsage(textInput: 5, audioInput: 25, textOutput: 4))
    }

    func testCustomRateWinsAndSelfHostedServersAreNotPricedAsHostedModels() throws {
        let catalog = PriceCatalog(cacheURL: nil)
        var custom = google
        custom.pricePerMinute = 0.06
        let price = try XCTUnwrap(catalog.price(for: "gemini-helium", provider: custom))
        XCTAssertEqual(price.source, .custom)
        XCTAssertEqual(price.cost(usage: TokenUsage(audioInput: 1000), seconds: 30)!, 0.03, accuracy: 1e-12)

        let local = ProviderConfig(
            name: "Local", baseURL: "http://localhost:8000/v1", format: .transcription, models: ["whisper-1"])
        XCTAssertNil(catalog.price(for: "whisper-1", provider: local))
        let googleProxy = ProviderConfig(
            name: "Proxy", baseURL: "https://example.org/v1beta", format: .gemini, models: ["gemini-helium"])
        XCTAssertNil(catalog.price(for: "gemini-helium", provider: googleProxy))
    }

    func testDurationPricedModelUsesSecondsAndUnknownRatesGiveNil() {
        let whisper = ModelPrice(perSecond: 0.0001)
        XCTAssertEqual(whisper.cost(usage: TokenUsage(), seconds: 30)!, 0.003, accuracy: 1e-12)
        XCTAssertEqual(whisper.cost(usage: TokenUsage(textInput: 10), seconds: 30)!, 0.003, accuracy: 1e-12)
        let inputOnly = ModelPrice(inputPerMillion: 1)
        XCTAssertNil(inputOnly.cost(usage: TokenUsage(textInput: 10, textOutput: 5), seconds: 1))
    }

    func testRefreshCachesOnlinePricesAndRevalidatesWithETag() async throws {
        let cache = try tempDirectory().appendingPathComponent("prices.json")
        var requests: [URLRequest] = []
        PriceListProtocol.handler = { request in
            requests.append(request)
            if request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" { return (304, [:], Data()) }
            return (200, ["ETag": "\"v1\""], Data(Self.sampleList.utf8))
        }
        defer { PriceListProtocol.handler = nil }

        let catalog = PriceCatalog(cacheURL: cache)
        XCTAssertTrue(catalog.needsRefresh)
        try await catalog.refresh(session: mockSession())
        XCTAssertEqual(requests.first?.url, PriceCatalog.sourceURL)
        XCTAssertNil(requests.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(catalog.needsRefresh)

        // Online prices override built-in ones, and survive a relaunch.
        let reopened = PriceCatalog(cacheURL: cache)
        let helium = try XCTUnwrap(reopened.price(for: "gemini-helium", provider: google))
        guard case .online = helium.source else { return XCTFail("Expected online price, got \(helium.source)") }
        XCTAssertEqual(helium.price.inputPerMillion!, 2.0, accuracy: 1e-9)
        // Models missing from the online list keep their built-in price.
        XCTAssertEqual(reopened.price(for: GeminiModelCatalog.transcribeLiveID, provider: google)?.source, .builtIn)

        try await reopened.refresh(session: mockSession(), force: true)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"v1\"")
        XCTAssertNotNil(reopened.price(for: "gemini-helium", provider: google))
    }

    func testFailedRefreshKeepsExistingPrices() async throws {
        PriceListProtocol.handler = { _ in (500, [:], Data()) }
        defer { PriceListProtocol.handler = nil }
        let catalog = PriceCatalog(cacheURL: nil)
        do {
            try await catalog.refresh(session: mockSession(), force: true)
            XCTFail("Expected failure")
        } catch {}
        XCTAssertEqual(catalog.price(for: "gemini-helium", provider: google)?.source, .builtIn)
        XCTAssertNil(catalog.updatedAt)
    }

    func testSettingsFromEarlierReleasesEnableOnlinePrices() throws {
        let legacy = try JSONEncoder().encode(AppSettings())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json.removeValue(forKey: "onlinePriceUpdates")
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.updatePricesOnline)
    }

    func testLivePriceListCoversGooglePresets() async throws {
        guard ProcessInfo.processInfo.environment["SADA_TEST_ONLINE_PRICES"] == "1" else {
            throw XCTSkip("Set SADA_TEST_ONLINE_PRICES=1 to download the real price list.")
        }
        let catalog = PriceCatalog(cacheURL: nil)
        try await catalog.refresh(force: true)
        for model in GeminiModelCatalog.presetModelIDs {
            let price = try XCTUnwrap(catalog.price(for: model, provider: google), model)
            guard case .online = price.source else { return XCTFail("\(model) missing from the online list") }
            print("\(model): \(price.price.summary)")
        }
    }

    func testPriceSummary() {
        XCTAssertEqual(
            PriceCatalog.builtIn["gemini/gemini-live-1"]?.summary,
            "$3.00/M audio in · $0.75/M text in · $4.50/M out · $12.00/M audio out")
        XCTAssertEqual(PriceCatalog.builtIn["gemini/gemini-helium"]?.summary, "$1.50/M in · $7.50/M out")
        XCTAssertEqual(ModelPrice(perSecond: 0.0001).summary, "$0.0060/min")
    }
}
