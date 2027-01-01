import XCTest

@testable import SadaCore

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var capturedRequests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.capturedRequests.append(request)
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class GeminiClientTests: XCTestCase {
    private var session: URLSession!
    private var client: GeminiClient!

    override func setUp() {
        super.setUp()
        MockURLProtocol.capturedRequests = []
        MockURLProtocol.handler = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
        client = GeminiClient(session: session)
    }

    override func tearDown() {
        MockURLProtocol.handler = nil
        MockURLProtocol.capturedRequests = []
        super.tearDown()
    }

    func testTranscribeAudioParsesTextTokensAndExactCostFor35FlashLite() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "mock-key")
            XCTAssertTrue(request.url?.absoluteString.contains("models/gemini-3.5-flash-lite:generateContent") == true)

            let bodyData = Self.readBody(from: request)
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let genConfig = json?["generationConfig"] as? [String: Any]
            let thinking = genConfig?["thinkingConfig"] as? [String: Any]
            XCTAssertEqual(thinking?["thinkingLevel"] as? String, "MINIMAL")

            let responseJSON = """
                {
                  "candidates": [
                    {
                      "content": {
                        "parts": [
                          { "text": "Build a fast macOS dictation tool." }
                        ]
                      }
                    }
                  ],
                  "usageMetadata": {
                    "promptTokenCount": 320,
                    "candidatesTokenCount": 8,
                    "thoughtsTokenCount": 0,
                    "totalTokenCount": 328,
                    "promptTokensDetails": [
                      { "modality": "TEXT", "tokenCount": 70 },
                      { "modality": "AUDIO", "tokenCount": 250 }
                    ]
                  }
                }
                """
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(responseJSON.utf8))
        }

        let spec = GeminiModelCatalog.spec(for: "gemini-3.5-flash-lite")
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 1, count: 640))
        let result = try await client.transcribeAudio(
            wavData: wav,
            durationSeconds: 10.0,
            apiKey: "mock-key",
            modelSpec: spec,
            style: .clean,
            customDictionary: ["Sada", "Supabase"]
        )

        XCTAssertEqual(result.text, "Build a fast macOS dictation tool.")
        XCTAssertEqual(result.textInputTokens, 70)
        XCTAssertEqual(result.audioInputTokens, 250)
        XCTAssertEqual(result.outputTokens, 8)
        // (70 * 0.30 + 250 * 0.30 + 8 * 2.50) / 1_000_000 = 0.000116
        let price = PriceCatalog.builtIn["gemini/gemini-3.5-flash-lite"]!
        XCTAssertEqual(price.cost(usage: result.usage, seconds: 10)!, 0.000116, accuracy: 0.0000001)
    }

    func testHeliumProviderSendsZeroThinkingBudget() async throws {
        MockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.lastPathComponent, "gemini-helium:generateContent")
            let body = try JSONSerialization.jsonObject(with: Self.readBody(from: request)) as? [String: Any]
            let config = body?["generationConfig"] as? [String: Any]
            XCTAssertEqual(config?["thinkingConfig"] as? [String: Int], ["thinkingBudget": 0])
            let json = #"{"candidates":[{"content":{"parts":[{"text":"Hello"}]}}]}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        let provider = ProviderConfig(
            name: "Google AI Studio", baseURL: GeminiClient.defaultBaseURL.absoluteString,
            format: .gemini, models: ["gemini-helium"])
        let result = try await ProviderClient(gemini: client).transcribe(
            provider: provider, key: "test", model: "gemini-helium", wavData: Data("RIFF".utf8),
            durationSeconds: 1, style: .clean, customDictionary: [])
        XCTAssertEqual(result.text, "Hello")
        XCTAssertEqual(GeminiModelCatalog.spec(for: "gemini-custom").thinkingMode, .none)
    }

    func testLiveTranscriptFormattingSendsTextToFlashLite() async throws {
        MockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.lastPathComponent, "gemini-3.5-flash-lite:generateContent")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.readBody(from: request)) as? [String: Any])
            let system =
                ((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String
            XCTAssertTrue(system?.contains("repeated words") == true)
            XCTAssertTrue(system?.contains("Never answer questions") == true)
            XCTAssertTrue(system?.contains("Sada") == true)
            let user =
                ((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String
            XCTAssertEqual(user, "<transcript>\nuh the the app is is fast\n</transcript>")
            let json =
                #"{"candidates":[{"content":{"parts":[{"text":"The app is fast."}]}}],"usageMetadata":{"promptTokenCount":300,"candidatesTokenCount":6}}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        let provider = ProviderConfig(
            name: "Google AI Studio", baseURL: GeminiClient.defaultBaseURL.absoluteString,
            format: .gemini, models: [GeminiModelCatalog.transcribeLiveID])
        XCTAssertTrue(ProviderClient.canFormat(provider: provider, model: GeminiModelCatalog.transcribeLiveID))
        XCTAssertFalse(ProviderClient.canFormat(provider: provider, model: GeminiModelCatalog.defaultModelId))
        let result = try await ProviderClient(gemini: client).format(
            provider: provider, key: "test", text: "uh the the app is is fast", customDictionary: ["Sada"])
        XCTAssertEqual(result.text, "The app is fast.")
        XCTAssertEqual(result.modelId, GeminiModelCatalog.defaultModelId)
        XCTAssertEqual(result.textInputTokens, 300)
        XCTAssertEqual(result.audioInputTokens, 0)
        XCTAssertEqual(result.outputTokens, 6)
    }

    func testCustomZeroBudgetModelUsesZeroThinkingBudgetAndPricing() async throws {
        MockURLProtocol.handler = { request in
            let bodyData = Self.readBody(from: request)
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let genConfig = json?["generationConfig"] as? [String: Any]
            let thinking = genConfig?["thinkingConfig"] as? [String: Any]
            XCTAssertEqual(thinking?["thinkingBudget"] as? Int, 0)

            let responseJSON = """
                {
                  "candidates": [{ "content": { "parts": [{ "text": "Hello world" }] } }],
                  "usageMetadata": {
                    "promptTokenCount": 300,
                    "candidatesTokenCount": 100,
                    "promptTokensDetails": [
                      { "modality": "TEXT", "tokenCount": 100 },
                      { "modality": "AUDIO", "tokenCount": 200 }
                    ]
                  }
                }
                """
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(responseJSON.utf8))
        }

        let spec = GeminiModelSpec(
            id: "gemini-2.5-flash-lite",
            displayName: "Gemini 2.5 Flash-Lite",
            summary: "Test",
            thinkingMode: .zeroBudget
        )
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 1, count: 640))
        let result = try await client.transcribeAudio(
            wavData: wav,
            durationSeconds: 8.0,
            apiKey: "key",
            modelSpec: spec,
            style: .verbatim,
            customDictionary: []
        )

        // (100 * 0.10 + 200 * 0.30 + 100 * 0.40) / 1_000_000 = 0.000110
        let price = ModelPrice(inputPerMillion: 0.10, audioInputPerMillion: 0.30, outputPerMillion: 0.40)
        XCTAssertEqual(price.cost(usage: result.usage, seconds: 8)!, 0.000110, accuracy: 0.0000001)
    }

    func testGemini4HydrogenUsesLowThinkingLevel() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertTrue(request.url?.absoluteString.contains("models/gemini-4-hydrogen:generateContent") == true)
            let bodyData = Self.readBody(from: request)
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let genConfig = json?["generationConfig"] as? [String: Any]
            let thinking = genConfig?["thinkingConfig"] as? [String: Any]
            XCTAssertEqual(thinking?["thinkingLevel"] as? String, "LOW")

            let okJSON = #"{"candidates":[{"content":{"parts":[{"text":"Gemini 4 Hydrogen works cleanly."}]}}]}"#
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(okJSON.utf8))
        }

        let spec = GeminiModelCatalog.spec(for: "gemini-4-hydrogen")
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 2, count: 320))
        let result = try await client.transcribeAudio(
            wavData: wav,
            durationSeconds: 1.5,
            apiKey: "key",
            modelSpec: spec,
            style: .clean,
            customDictionary: []
        )

        XCTAssertEqual(result.text, "Gemini 4 Hydrogen works cleanly.")
    }

    func testThinkingConfig400TriggersAutomaticFallbackRetry() async throws {
        var attempt = 0
        MockURLProtocol.handler = { request in
            attempt += 1
            let bodyData = Self.readBody(from: request)
            let json = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            let genConfig = json?["generationConfig"] as? [String: Any]

            if attempt == 1 {
                XCTAssertNotNil(genConfig?["thinkingConfig"])
                let errJSON = #"{"error": {"message": "Thinking level MINIMAL is not supported for this model"}}"#
                let http = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (http, Data(errJSON.utf8))
            } else {
                XCTAssertNil(genConfig?["thinkingConfig"])
                let okJSON = #"{"candidates":[{"content":{"parts":[{"text":"Recovered cleanly."}]}}]}"#
                let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (http, Data(okJSON.utf8))
            }
        }

        let spec = GeminiModelCatalog.spec(for: "gemini-3.5-flash-lite")
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 2, count: 320))
        let result = try await client.transcribeAudio(
            wavData: wav,
            durationSeconds: 2.0,
            apiKey: "key",
            modelSpec: spec,
            style: .clean,
            customDictionary: []
        )

        XCTAssertEqual(attempt, 2)
        XCTAssertEqual(result.text, "Recovered cleanly.")
    }

    func testTransient503RetriesOnceAndSucceeds() async throws {
        var attempt = 0
        MockURLProtocol.handler = { request in
            attempt += 1
            if attempt == 1 {
                let http = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (http, Data(#"{"error":{"message":"Service temporarily overloaded"}}"#.utf8))
            }
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(#"{"candidates":[{"content":{"parts":[{"text":"Second try worked."}]}}]}"#.utf8))
        }

        let spec = GeminiModelCatalog.spec(for: "gemini-3.5-flash-lite")
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 2, count: 320))
        let result = try await client.transcribeAudio(
            wavData: wav,
            durationSeconds: 1.0,
            apiKey: "key",
            modelSpec: spec,
            style: .clean,
            customDictionary: []
        )

        XCTAssertEqual(attempt, 2)
        XCTAssertEqual(result.text, "Second try worked.")
    }

    func testUnauthorizedErrorMapsCleanly() async {
        MockURLProtocol.handler = { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (http, Data(#"{"error":{"message":"API key not valid"}}"#.utf8))
        }

        let spec = GeminiModelCatalog.spec(for: "gemini-3.5-flash-lite")
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: Data(repeating: 2, count: 320))
        do {
            _ = try await client.transcribeAudio(
                wavData: wav,
                durationSeconds: 1.0,
                apiKey: "bad-key",
                modelSpec: spec,
                style: .clean,
                customDictionary: []
            )
            XCTFail("Expected unauthorized error")
        } catch let error as GeminiClientError {
            XCTAssertEqual(error, .unauthorized("API key not valid"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testConnectionCheckSucceeds() async throws {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (http, Data(#"{"name":"models/gemini-3.5-flash-lite","displayName":"Gemini 3.5 Flash-Lite"}"#.utf8))
        }

        let check = try await client.testConnection(apiKey: "valid-key", modelId: "gemini-3.5-flash-lite")
        XCTAssertEqual(check.modelId, "gemini-3.5-flash-lite")
        XCTAssertEqual(check.displayName, "Gemini 3.5 Flash-Lite")
        XCTAssertGreaterThanOrEqual(check.latencyMs, 1)
    }

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count > 0 {
                data.append(buffer, count: count)
            } else {
                break
            }
        }
        return data
    }
}

extension GeminiClientTests {
    func testProviderDiscoveryAndAudioRequests() async throws {
        let service = ProviderClient(session: session)
        var provider = ProviderConfig(
            name: "Custom", baseURL: "https://example.org/api/v1",
            format: .transcription, models: [])
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer example")
            let url = try XCTUnwrap(request.url)
            let json: String
            switch url.path {
            case "/api/v1/models":
                json = #"{"data":[{"id":"text-only"},{"id":"whisper-1"},{"id":"gpt-audio"},{"id":"whisper-1"}]}"#
            case "/api/v1/audio/transcriptions":
                let body = String(decoding: Self.readBody(from: request), as: UTF8.self)
                XCTAssertTrue(body.contains("name=\"file\"; filename=\"audio.wav\""))
                XCTAssertTrue(body.contains("RIFF"))
                XCTAssertTrue(body.contains("Sada"))
                XCTAssertTrue(body.contains("whisper-1"))
                json = #"{"text":"Hello"}"#
            case "/api/v1/chat/completions":
                let body = try JSONSerialization.jsonObject(with: Self.readBody(from: request)) as? [String: Any]
                let messages = try XCTUnwrap(body?["messages"] as? [[String: Any]])
                let input = messages.last?["content"] as? [[String: Any]]
                let audio = input?.first?["input_audio"] as? [String: String]
                XCTAssertEqual(audio?["data"], Data("RIFF".utf8).base64EncodedString())
                XCTAssertEqual(audio?["format"], "wav")
                json =
                    #"{"choices":[{"message":{"content":"Hello"}}],"usage":{"prompt_tokens":11,"prompt_tokens_details":{"audio_tokens":5},"completion_tokens":2}}"#
            default: throw URLError(.badURL)
            }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        for format in [ProviderFormat.transcription, .chat] {
            provider.format = format
            let ids = try await service.discover(provider: provider, key: "example")
            XCTAssertEqual(ids, [format == .chat ? "gpt-audio" : "whisper-1"])
            let response = try await service.transcribe(
                provider: provider, key: "example", model: try XCTUnwrap(ids.first),
                wavData: Data("RIFF".utf8), durationSeconds: 30,
                style: .clean, customDictionary: ["Sada"])
            XCTAssertEqual(response.text, "Hello")
            XCTAssertEqual(response.textInputTokens, format == .chat ? 6 : 0)
            XCTAssertNil(PriceCatalog(cacheURL: nil).price(for: response.modelId, provider: provider))
            provider.pricePerMinute = 0.02
            XCTAssertEqual(
                PriceCatalog(cacheURL: nil).price(for: response.modelId, provider: provider)?
                    .cost(usage: response.usage, seconds: 30), 0.01)
            provider.pricePerMinute = nil
        }
    }

    func testEndpointRestrictions() throws {
        var provider = ProviderConfig(name: "Test", baseURL: "", format: .chat, models: [])
        for base in [
            "http://example.com", "https://user:pw@example.org", "https://example.org?key=test",
            "file:///tmp/test", "http://localhost.example.org", "https://example.org/#frag",
        ] {
            provider.baseURL = base
            XCTAssertThrowsError(try ProviderClient.validate(provider: provider, key: "test"))
        }
        for base in ["http://localhost:8080/v1", "http://127.0.0.1", "http://[::1]"] {
            provider.baseURL = base
            XCTAssertNoThrow(try ProviderClient.validate(provider: provider, key: ""))
        }
    }

    func testCustomGeminiUsesConfiguredEndpointAndModel() async throws {
        let provider = ProviderConfig(
            name: "Custom Gemini", baseURL: "https://example.org/v1beta",
            format: .gemini, models: ["gemini-custom"])
        MockURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://example.org/v1beta/models/gemini-custom:generateContent")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "custom")
            let json = #"{"candidates":[{"content":{"parts":[{"text":"Test"}]}}]}"#
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        let response = try await ProviderClient(session: session).transcribe(
            provider: provider, key: "custom", model: "gemini-custom", wavData: Data("RIFF".utf8),
            durationSeconds: 1, style: .clean, customDictionary: [])
        XCTAssertEqual(response.text, "Test")
        XCTAssertNil(PriceCatalog(cacheURL: nil).price(for: response.modelId, provider: provider))
    }
}

extension GeminiClientTests {
    func testProviderRejectsFailuresWithoutEchoingResponseOrTryingFallback() async throws {
        let service = ProviderClient(session: session)
        let provider = ProviderConfig(
            name: "Custom", baseURL: "https://example.org/v1",
            format: .transcription, models: ["whisper"])
        for code in [307, 401, 403, 404, 429, 500, 200] {
            MockURLProtocol.capturedRequests = []
            MockURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
                return (response, Data("untrusted-echo-secret".utf8))
            }
            do {
                _ = try await service.transcribe(
                    provider: provider, key: "echo-secret", model: "whisper",
                    wavData: Data("RIFF".utf8), durationSeconds: 1,
                    style: .clean, customDictionary: [])
                XCTFail("Expected an error for HTTP \(code) with an invalid transcript")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("echo-secret"))
            }
            XCTAssertEqual(MockURLProtocol.capturedRequests.count, 1)
        }
    }
}

extension GeminiClientTests {
    func testWarmupUsesProviderOriginAndSendsOnlySelectedModel() async throws {
        let service = ProviderClient(session: session)
        var provider = ProviderConfig(
            name: "Local", baseURL: "https://asr.example.com:8771/v1",
            format: .transcription, models: ["my+voice&v1"])
        let legacy = try JSONDecoder().decode(ProviderConfig.self, from: JSONEncoder().encode(provider))
        XCTAssertNil(legacy.warmupPath)
        try await service.warmUp(provider: legacy, key: "token", model: provider.models[0])
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)

        provider.warmupPath = "/custom/warmup"
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.url?.absoluteString, "https://asr.example.com:8771/custom/warmup?model=my%2Bvoice%26v1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token")
            XCTAssertTrue(Self.readBody(from: request).isEmpty)
            return (
                HTTPURLResponse(
                    url: try XCTUnwrap(request.url), statusCode: 204,
                    httpVersion: nil, headerFields: nil)!, Data()
            )
        }
        try await service.warmUp(provider: provider, key: "token", model: provider.models[0])
        for invalid in ["", "/", "//other.host/load", "https://other.host", "/../load", "/load?key=x", "/load#x"] {
            provider.warmupPath = invalid
            XCTAssertThrowsError(try ProviderClient.validate(provider: provider, key: "token"))
        }
        XCTAssertEqual(MockURLProtocol.capturedRequests.count, 1)
    }
}

extension GeminiClientTests {
    func testCleanPromptsShareDictionaryRules() {
        let terms = ["  Sada", " ", "SwiftUI\n"]
        for dictionary in [terms, []] {
            let prompts = [
                GeminiClient.buildSystemPrompt(style: .clean, customDictionary: dictionary),
                GeminiClient.buildFormattingPrompt(customDictionary: dictionary),
            ]
            for prompt in prompts {
                if dictionary.isEmpty {
                    XCTAssertFalse(prompt.contains("Preferred spelling"))
                } else {
                    XCTAssertTrue(
                        prompt.hasSuffix("Preferred spelling for domain terms, names, or vocabulary: Sada, SwiftUI."))
                }
            }
        }
    }
}
