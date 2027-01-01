import Foundation

public enum GeminiClientError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidModelId
    case emptyAudio
    case unauthorized(String)
    case rateLimited(String)
    case modelNotFound(String)
    case apiError(statusCode: Int, message: String)
    case invalidResponse
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Add your Google AI Studio API key in Settings first."
        case .invalidModelId:
            return "Invalid Gemini model ID."
        case .emptyAudio:
            return "No audio data to transcribe."
        case .unauthorized(let detail):
            return detail.isEmpty ? "Invalid Google AI Studio API key. Check Settings." : "API key rejected: \(detail)"
        case .rateLimited(let detail):
            return detail.isEmpty
                ? "Gemini rate limit reached. Wait a moment or switch model." : "Rate limit reached: \(detail)"
        case .modelNotFound(let model):
            return "Model '\(model)' was not found for your API key. Try switching models in Settings."
        case .apiError(let code, let message):
            return "Gemini API error (\(code)): \(message)"
        case .invalidResponse:
            return "Received an unexpected response from Google AI Studio."
        case .networkError(let message):
            return "Network error: \(message)"
        }
    }
}

/// Lightweight, direct REST client for Google AI Studio (`generativelanguage.googleapis.com`).
public final class GeminiClient: @unchecked Sendable {
    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!

    private let session: URLSession
    private let baseURL: URL

    public init(
        session: URLSession? = nil,
        baseURL: URL = GeminiClient.defaultBaseURL
    ) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 45
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
        self.baseURL = baseURL
    }

    // MARK: - Transcription

    public func transcribeAudio(
        wavData: Data,
        durationSeconds: Double,
        apiKey: String,
        modelSpec: GeminiModelSpec,
        style: DictationStyle,
        customDictionary: [String]
    ) async throws -> TranscriptionResponse {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        guard !wavData.isEmpty else {
            throw GeminiClientError.emptyAudio
        }

        let modelId = modelSpec.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelId.isEmpty else {
            throw GeminiClientError.invalidModelId
        }

        let startTime = Date()
        do {
            return try await performTranscribe(
                wavData: wavData,
                durationSeconds: durationSeconds,
                apiKey: trimmedKey,
                modelSpec: modelSpec,
                style: style,
                customDictionary: customDictionary,
                includeThinkingConfig: modelSpec.thinkingMode != .none,
                startTime: startTime,
                retriesRemaining: 1
            )
        } catch let error as GeminiClientError {
            // If a model rejects thinkingConfig with HTTP 400, retry cleanly without thinkingConfig.
            if case .apiError(let code, let message) = error,
                code == 400,
                modelSpec.thinkingMode != .none,
                Self.isThinkingConfigError(message)
            {
                return try await performTranscribe(
                    wavData: wavData,
                    durationSeconds: durationSeconds,
                    apiKey: trimmedKey,
                    modelSpec: modelSpec,
                    style: style,
                    customDictionary: customDictionary,
                    includeThinkingConfig: false,
                    startTime: startTime,
                    retriesRemaining: 0
                )
            }
            throw error
        }
    }

    /// Lightweight verification of API key + model availability (costs 0 tokens).
    public func testConnection(apiKey: String, modelId: String) async throws -> ModelConnectionCheck {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.missingAPIKey
        }
        let cleanModel = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else {
            throw GeminiClientError.invalidModelId
        }

        guard let url = modelEndpointURL(modelId: cleanModel, suffix: nil) else {
            throw GeminiClientError.invalidModelId
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let start = Date()
        let (data, response) = try await executeRequest(request)
        let latencyMs = max(1, Int(Date().timeIntervalSince(start) * 1000))

        try validateHTTPStatus(response: response, data: data, modelId: cleanModel)

        struct ModelMeta: Decodable {
            let name: String?
            let displayName: String?
        }

        let decoded = try? JSONDecoder().decode(ModelMeta.self, from: data)
        return ModelConnectionCheck(
            modelId: cleanModel,
            displayName: decoded?.displayName ?? cleanModel,
            latencyMs: latencyMs
        )
    }

    /// Lists available `generateContent`-capable models for the user's AI Studio key.
    public func fetchAvailableModels(apiKey: String) async throws -> [String] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw GeminiClientError.missingAPIKey
        }

        let url = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")

        let (data, response) = try await executeRequest(request)
        try validateHTTPStatus(response: response, data: data, modelId: "models")

        struct ModelsList: Decodable {
            struct Item: Decodable {
                let name: String
                let supportedGenerationMethods: [String]?
            }
            let models: [Item]?
        }

        guard let decoded = try? JSONDecoder().decode(ModelsList.self, from: data) else {
            throw GeminiClientError.invalidResponse
        }

        return (decoded.models ?? [])
            .filter {
                ($0.supportedGenerationMethods ?? []).contains("generateContent")
                    || GeminiModelCatalog.liveIDs.contains($0.name.replacingOccurrences(of: "models/", with: ""))
            }
            .map { $0.name.replacingOccurrences(of: "models/", with: "") }
            .filter { $0.contains("gemini") }
    }

    // MARK: - Formatting

    /// Cleans up a raw transcript (e.g. from Gemini Live, which returns literal speech recognition) with a text model.
    public func formatTranscript(
        _ transcript: String,
        apiKey: String,
        modelSpec: GeminiModelSpec = GeminiModelCatalog.spec(for: GeminiModelCatalog.defaultModelId),
        customDictionary: [String],
        retriesRemaining: Int = 1
    ) async throws -> TranscriptionResponse {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw GeminiClientError.missingAPIKey }
        guard let url = modelEndpointURL(modelId: modelSpec.id, suffix: ":generateContent") else {
            throw GeminiClientError.invalidModelId
        }
        var generationConfig: [String: Any] = ["temperature": 0.0]
        switch modelSpec.thinkingMode {
        case .minimalLevel: generationConfig["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
        case .lowLevel: generationConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
        case .zeroBudget: generationConfig["thinkingConfig"] = ["thinkingBudget": 0]
        case .none: break
        }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": Self.buildFormattingPrompt(customDictionary: customDictionary)]]],
            "contents": [["role": "user", "parts": [["text": "<transcript>\n\(transcript)\n</transcript>"]]]],
            "generationConfig": generationConfig,
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let start = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await executeRequest(request)
        } catch GeminiClientError.networkError(let message) {
            guard retriesRemaining > 0 else { throw GeminiClientError.networkError(message) }
            return try await formatTranscript(
                transcript, apiKey: key, modelSpec: modelSpec,
                customDictionary: customDictionary, retriesRemaining: retriesRemaining - 1)
        }
        if let http = response as? HTTPURLResponse, [500, 503].contains(http.statusCode), retriesRemaining > 0 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            return try await formatTranscript(
                transcript, apiKey: key, modelSpec: modelSpec,
                customDictionary: customDictionary, retriesRemaining: retriesRemaining - 1)
        }
        try validateHTTPStatus(response: response, data: data, modelId: modelSpec.id)
        guard let decoded = try? JSONDecoder().decode(GenerateContentAPIResponse.self, from: data) else {
            throw GeminiClientError.invalidResponse
        }
        let raw = (decoded.candidates?.first?.content?.parts ?? [])
            .filter { $0.thought != true }
            .compactMap { $0.text }
            .joined()
        let usage = decoded.usageMetadata
        return TranscriptionResponse(
            text: sanitizeTranscript(raw),
            modelId: modelSpec.id,
            latencyMs: max(1, Int(Date().timeIntervalSince(start) * 1000)),
            textInputTokens: usage?.promptTokenCount ?? 0,
            audioInputTokens: 0,
            outputTokens: usage?.candidatesTokenCount ?? 0,
            thoughtTokens: usage?.thoughtsTokenCount ?? 0
        )
    }

    // MARK: - Private Execution

    private func performTranscribe(
        wavData: Data,
        durationSeconds: Double,
        apiKey: String,
        modelSpec: GeminiModelSpec,
        style: DictationStyle,
        customDictionary: [String],
        includeThinkingConfig: Bool,
        startTime: Date,
        retriesRemaining: Int
    ) async throws -> TranscriptionResponse {
        guard let url = modelEndpointURL(modelId: modelSpec.id, suffix: ":generateContent") else {
            throw GeminiClientError.invalidModelId
        }

        let bodyDict = buildRequestPayload(
            wavData: wavData,
            modelSpec: modelSpec,
            style: style,
            customDictionary: customDictionary,
            includeThinkingConfig: includeThinkingConfig
        )

        let jsonData = try JSONSerialization.data(withJSONObject: bodyDict, options: [])

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = jsonData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await executeRequest(request)
        } catch let error as GeminiClientError {
            if case .networkError = error, retriesRemaining > 0 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                return try await performTranscribe(
                    wavData: wavData,
                    durationSeconds: durationSeconds,
                    apiKey: apiKey,
                    modelSpec: modelSpec,
                    style: style,
                    customDictionary: customDictionary,
                    includeThinkingConfig: includeThinkingConfig,
                    startTime: startTime,
                    retriesRemaining: retriesRemaining - 1
                )
            }
            throw error
        }

        // Retry once on transient 503/500 service hiccup
        if let http = response as? HTTPURLResponse,
            http.statusCode == 503 || http.statusCode == 500,
            retriesRemaining > 0
        {
            try? await Task.sleep(nanoseconds: 450_000_000)
            return try await performTranscribe(
                wavData: wavData,
                durationSeconds: durationSeconds,
                apiKey: apiKey,
                modelSpec: modelSpec,
                style: style,
                customDictionary: customDictionary,
                includeThinkingConfig: includeThinkingConfig,
                startTime: startTime,
                retriesRemaining: retriesRemaining - 1
            )
        }

        try validateHTTPStatus(response: response, data: data, modelId: modelSpec.id)

        let decoded: GenerateContentAPIResponse
        do {
            decoded = try JSONDecoder().decode(GenerateContentAPIResponse.self, from: data)
        } catch {
            throw GeminiClientError.invalidResponse
        }

        let rawText = (decoded.candidates?.first?.content?.parts ?? [])
            .filter { $0.thought != true }
            .compactMap { $0.text }
            .joined()

        let cleanedText = sanitizeTranscript(rawText)
        let latencyMs = max(1, Int(Date().timeIntervalSince(startTime) * 1000))

        let usage = extractTokenUsage(
            from: decoded.usageMetadata,
            durationSeconds: durationSeconds
        )

        return TranscriptionResponse(
            text: cleanedText,
            modelId: modelSpec.id,
            latencyMs: latencyMs,
            textInputTokens: usage.textInputTokens,
            audioInputTokens: usage.audioInputTokens,
            outputTokens: usage.outputTokens,
            thoughtTokens: usage.thoughtTokens
        )
    }

    private func buildRequestPayload(
        wavData: Data,
        modelSpec: GeminiModelSpec,
        style: DictationStyle,
        customDictionary: [String],
        includeThinkingConfig: Bool
    ) -> [String: Any] {
        let systemPrompt = Self.buildSystemPrompt(style: style, customDictionary: customDictionary)
        let audioBase64 = wavData.base64EncodedString()

        var generationConfig: [String: Any] = [
            "temperature": 0.0
        ]

        if includeThinkingConfig {
            switch modelSpec.thinkingMode {
            case .minimalLevel:
                generationConfig["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            case .lowLevel:
                generationConfig["thinkingConfig"] = ["thinkingLevel": "LOW"]
            case .zeroBudget:
                generationConfig["thinkingConfig"] = ["thinkingBudget": 0]
            case .none:
                break
            }
        }

        return [
            "systemInstruction": [
                "parts": [
                    ["text": systemPrompt]
                ]
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        [
                            "inlineData": [
                                "mimeType": "audio/wav",
                                "data": audioBase64,
                            ]
                        ]
                    ],
                ]
            ],
            "generationConfig": generationConfig,
        ]
    }

    private func modelEndpointURL(modelId: String, suffix: String?) -> URL? {
        let clean =
            modelId
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "models/", with: "")
        guard !clean.isEmpty,
            let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else {
            return nil
        }
        let pathSuffix = suffix ?? ""
        return URL(string: "\(baseURL.absoluteString)/models/\(encoded)\(pathSuffix)")
    }

    private func executeRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request, delegate: RejectRedirects.shared)
        } catch {
            throw GeminiClientError.networkError(error.localizedDescription)
        }
    }

    private func validateHTTPStatus(response: URLResponse, data: Data, modelId: String) throws {
        guard let http = response as? HTTPURLResponse else {
            throw GeminiClientError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let apiMessage = extractAPIErrorMessage(from: data)
            switch http.statusCode {
            case 401, 403:
                throw GeminiClientError.unauthorized(apiMessage)
            case 404:
                throw GeminiClientError.modelNotFound(modelId)
            case 429:
                throw GeminiClientError.rateLimited(apiMessage)
            default:
                let fallback =
                    apiMessage.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: http.statusCode) : apiMessage
                throw GeminiClientError.apiError(statusCode: http.statusCode, message: fallback)
            }
        }
    }

    private func extractAPIErrorMessage(from data: Data) -> String {
        struct ErrorEnvelope: Decodable {
            struct Inner: Decodable {
                let message: String?
            }
            let error: Inner?
        }
        if let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
            let msg = envelope.error?.message
        {
            return msg
        }
        return ""
    }

    private static func isThinkingConfigError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("thinking")
            || lower.contains("minimal")
            || lower.contains("budget")
            || lower.contains("generationconfig")
    }

    private func sanitizeTranscript(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip accidental surrounding markdown fences if a model ever adds them
        if text.hasPrefix("```") && text.hasSuffix("```") {
            let lines = text.components(separatedBy: .newlines)
            if lines.count >= 3 {
                text = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(
                    in: .whitespacesAndNewlines)
            }
        }
        // Guard against common empty-silence sentinel phrases
        let lower = text.lowercased()
        if lower == "[silence]" || lower == "(silence)" || lower == "[no speech]" || lower == "no speech detected." {
            return ""
        }
        return text
    }

    private struct ParsedTokenUsage {
        let textInputTokens: Int
        let audioInputTokens: Int
        let outputTokens: Int
        let thoughtTokens: Int
    }

    private func extractTokenUsage(
        from metadata: GenerateContentAPIResponse.UsageMetadata?,
        durationSeconds: Double
    ) -> ParsedTokenUsage {
        guard let metadata else {
            let estimatedAudio = max(1, Int((durationSeconds * 25.0).rounded()))
            return ParsedTokenUsage(
                textInputTokens: 90,
                audioInputTokens: estimatedAudio,
                outputTokens: 0,
                thoughtTokens: 0
            )
        }

        let promptTotal = metadata.promptTokenCount ?? 0
        let outputTokens = metadata.candidatesTokenCount ?? 0
        let thoughtTokens = metadata.thoughtsTokenCount ?? 0

        if let details = metadata.promptTokensDetails, !details.isEmpty {
            var audioTokens = 0
            var textTokens = 0
            for item in details {
                let count = item.tokenCount ?? 0
                if item.modality?.uppercased() == "AUDIO" {
                    audioTokens += count
                } else {
                    textTokens += count
                }
            }
            return ParsedTokenUsage(
                textInputTokens: textTokens,
                audioInputTokens: audioTokens,
                outputTokens: outputTokens,
                thoughtTokens: thoughtTokens
            )
        }

        // Fallback split when promptTokensDetails isn't populated: Google bills audio at 25 tokens/sec.
        let estimatedAudio = min(promptTotal, max(0, Int((durationSeconds * 25.0).rounded())))
        let remainingText = max(0, promptTotal - estimatedAudio)
        return ParsedTokenUsage(
            textInputTokens: remainingText,
            audioInputTokens: estimatedAudio,
            outputTokens: outputTokens,
            thoughtTokens: thoughtTokens
        )
    }
}

// MARK: - API Response Decoding

private struct GenerateContentAPIResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String?
                let thought: Bool?
            }
            let parts: [Part]?
        }
        let content: Content?
    }

    struct UsageMetadata: Decodable {
        struct ModalityDetail: Decodable {
            let modality: String?
            let tokenCount: Int?
        }
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let thoughtsTokenCount: Int?
        let totalTokenCount: Int?
        let promptTokensDetails: [ModalityDetail]?
    }

    let candidates: [Candidate]?
    let usageMetadata: UsageMetadata?
}
