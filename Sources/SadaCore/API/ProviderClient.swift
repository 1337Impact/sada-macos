import Foundation

// Never replay a recording or a custom authentication header at another endpoint.
final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = RejectRedirects()
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct ProviderError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public final class ProviderClient: Sendable {
    private let gemini: GeminiClient
    let session: URLSession

    public init(gemini: GeminiClient = GeminiClient(), session: URLSession = .shared) {
        self.gemini = gemini
        self.session = session
    }

    @discardableResult
    public static func validate(provider: ProviderConfig, key: String) throws -> URL {
        try validateConfiguration(provider: provider, newKey: key)
    }

    // A nil key means the existing credential is unchanged. Requests always validate the actual key.
    @discardableResult
    static func validateConfiguration(provider: ProviderConfig, newKey: String?) throws -> URL {
        guard let url = URL(string: provider.baseURL, encodingInvalidCharacters: false),
            let host = url.host?.lowercased(), !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else {
            throw ProviderError("Enter an API base URL without credentials, query, or fragment.")
        }
        let local = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard url.scheme?.lowercased() == "https" || (local && url.scheme?.lowercased() == "http") else {
            throw ProviderError("Use HTTPS for remote providers. HTTP is allowed on localhost.")
        }
        if let key = newKey,
            key.contains(where: { $0.isNewline })
                || ((!local || provider.format == .gemini) && key.trimmingCharacters(in: .whitespaces).isEmpty)
        {
            throw ProviderError("Enter a valid API key for this endpoint.")
        }
        if let path = provider.warmupPath {
            let segments = path.split(separator: "/")
            guard path.hasPrefix("/"), !path.hasPrefix("//"), !segments.isEmpty,
                !segments.contains("."), !segments.contains(".."),
                path.allSatisfy({ $0.isLetter || $0.isNumber || "/-._~".contains($0) })
            else {
                throw ProviderError("Enter a warmup path like /warmup without a host or query.")
            }
        }
        return url
    }

    func warmUp(provider: ProviderConfig, key: String, model: String) async throws {
        guard let path = provider.warmupPath else { return }
        let base = try Self.validate(provider: provider, key: key)
        // Replace the API prefix (often /v1) while keeping the original host and port.
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw ProviderError("Invalid provider URL.")
        }
        components.path = path
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw ProviderError("Invalid warmup endpoint.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        if provider.format == .gemini {
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        } else if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let (_, response) = try await session.data(for: request, delegate: RejectRedirects.shared)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ProviderError("Warmup request failed.")
        }
    }

    private func geminiClient(_ url: URL) -> GeminiClient {
        url == GeminiClient.defaultBaseURL ? gemini : GeminiClient(session: session, baseURL: url)
    }

    private func send(_ request: URLRequest, key: String) async throws -> [String: Any] {
        var request = request
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request, delegate: RejectRedirects.shared)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Providers explain most failures (no credits, bad model) in the body; keep that reason.
        let detail = Self.errorDetail(data).map { " Provider said: \($0)" } ?? ""
        switch code {
        case 200..<300: break
        case 300..<400: throw ProviderError("Redirect blocked. Enter the final API base URL.")
        case 401, 403:
            throw ProviderError("The provider rejected access. Check the API key and model permissions." + detail)
        case 402: throw ProviderError("Payment required. Check your provider's credits or billing." + detail)
        case 404: throw ProviderError("Endpoint or model unavailable. Check the base URL and API format." + detail)
        case 429: throw ProviderError("Rate limit or quota reached. Try again later." + detail)
        default: throw ProviderError("Provider request failed (HTTP \(code))." + detail)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError("Expected a JSON response. Check the API base URL.")
        }
        return object
    }

    /// A short, single-line error message from an error response body, if it has one.
    static func errorDetail(_ data: Data) -> String? {
        var message: String?
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any] {
                message = error["message"] as? String
            } else {
                message = json["error"] as? String ?? json["message"] as? String ?? json["detail"] as? String
            }
        }
        let line = message?.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard let line, !line.isEmpty else { return nil }
        return line.count > 240 ? String(line.prefix(240)) + "…" : line
    }

    public func discover(provider: ProviderConfig, key: String) async throws -> [String] {
        let base = try Self.validate(provider: provider, key: key)
        if provider.format == .gemini { return try await geminiClient(base).fetchAvailableModels(apiKey: key) }
        let json = try await send(URLRequest(url: base.appendingPathComponent("models")), key: key)
        guard let rows = json["data"] as? [[String: Any]] else {
            throw ProviderError("Model discovery unavailable. Enter a model ID manually.")
        }
        if provider.format == .realtime16k {
            return rows.compactMap { $0["id"] as? String }
        }
        let hints =
            provider.format == .realtime
            ? ["live-transcribe", "4o-transcribe", "4o-mini-transcribe", "whisper-1"]
            : provider.format == .transcription
                ? ["transcrib", "transcript", "whisper", "speech-to-text", "stt"] : ["audio", "omni"]
        let ids = rows.compactMap { $0["id"] as? String }.filter { id in
            hints.contains { id.lowercased().contains($0) }
        }
        return Set(ids).sorted()
    }

    /// Whether a raw transcript from this provider and model can get a Clean formatting pass.
    public static func canFormat(provider: ProviderConfig, model: String) -> Bool {
        provider.format == .gemini && GeminiModelCatalog.liveIDs.contains(model)
    }

    /// Formats a raw transcript into clean text with the provider's fast text model.
    public func format(provider: ProviderConfig, key: String, text: String, customDictionary: [String]) async throws
        -> TranscriptionResponse
    {
        let base = try Self.validate(provider: provider, key: key)
        guard provider.format == .gemini else { throw ProviderError("Formatting needs a Google AI Studio provider.") }
        return try await geminiClient(base).formatTranscript(text, apiKey: key, customDictionary: customDictionary)
    }

    public func transcribe(
        provider: ProviderConfig, key: String, model: String, wavData: Data,
        durationSeconds: Double, style: DictationStyle, customDictionary: [String]
    ) async throws -> TranscriptionResponse {
        let base = try Self.validate(provider: provider, key: key)
        guard !provider.usesRealtime(model) else { throw ProviderError("Start a realtime session for this model.") }
        guard !wavData.isEmpty else { throw GeminiClientError.emptyAudio }
        guard !model.isEmpty, !model.contains(where: { $0.isNewline }) else { throw ProviderError("Invalid model ID.") }
        if provider.format == .gemini {
            return try await geminiClient(base).transcribeAudio(
                wavData: wavData, durationSeconds: durationSeconds, apiKey: key,
                modelSpec: GeminiModelCatalog.spec(for: model), style: style, customDictionary: customDictionary)
        }
        let speech = provider.format == .transcription
        let path = speech ? "audio/transcriptions" : "chat/completions"
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = "POST"
        if speech {
            let boundary = UUID().uuidString
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            func append(_ string: String) { body.append(contentsOf: string.utf8) }
            func field(_ name: String, _ value: String) {
                append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
            }
            field("model", model)
            if !customDictionary.isEmpty { field("prompt", customDictionary.joined(separator: ", ")) }
            append(
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n"
            )
            body.append(wavData)
            append("\r\n--\(boundary)--\r\n")
            request.httpBody = body
        } else {
            let prompt = GeminiClient.buildSystemPrompt(style: style, customDictionary: customDictionary)
            let audio = ["data": wavData.base64EncodedString(), "format": "wav"]
            let messages: [[String: Any]] = [
                ["role": "system", "content": prompt],
                ["role": "user", "content": [["type": "input_audio", "input_audio": audio]]],
            ]
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": messages])
        }
        let start = Date()
        let json = try await send(request, key: key)
        let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        guard let text = (speech ? json["text"] : message?["content"]) as? String else {
            throw ProviderError("No transcript in response. Check the model and API format.")
        }
        let usage = json["usage"] as? [String: Any]
        let details = usage?[speech ? "input_token_details" : "prompt_tokens_details"] as? [String: Int]
        let audio = max(0, details?["audio_tokens"] ?? 0)
        let input = usage?[speech ? "input_tokens" : "prompt_tokens"] as? Int ?? 0
        let output = usage?[speech ? "output_tokens" : "completion_tokens"] as? Int ?? 0
        return TranscriptionResponse(
            text: text, modelId: model, latencyMs: max(1, Int(Date().timeIntervalSince(start) * 1000)),
            textInputTokens: max(0, max(0, input) - audio), audioInputTokens: audio,
            outputTokens: max(0, output), thoughtTokens: 0)
    }
}
