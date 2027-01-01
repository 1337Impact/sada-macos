import Foundation

/// Tokens a provider reported for one dictation.
public struct TokenUsage: Sendable, Equatable {
    public var textInput: Int
    public var audioInput: Int
    public var textOutput: Int
    public var audioOutput: Int
    public var thoughts: Int

    public init(textInput: Int = 0, audioInput: Int = 0, textOutput: Int = 0, audioOutput: Int = 0, thoughts: Int = 0) {
        self.textInput = textInput
        self.audioInput = audioInput
        self.textOutput = textOutput
        self.audioOutput = audioOutput
        self.thoughts = thoughts
    }

    public var total: Int { textInput + audioInput + textOutput + audioOutput + thoughts }
}

/// Model prices in USD per 1M tokens, or per second of audio for duration-billed models.
/// A missing audio or reasoning rate falls back to the matching text rate.
public struct ModelPrice: Codable, Sendable, Equatable {
    public var inputPerMillion: Double?
    public var audioInputPerMillion: Double?
    public var outputPerMillion: Double?
    public var audioOutputPerMillion: Double?
    public var reasoningPerMillion: Double?
    public var perSecond: Double?

    public init(
        inputPerMillion: Double? = nil, audioInputPerMillion: Double? = nil, outputPerMillion: Double? = nil,
        audioOutputPerMillion: Double? = nil, reasoningPerMillion: Double? = nil, perSecond: Double? = nil
    ) {
        self.inputPerMillion = inputPerMillion
        self.audioInputPerMillion = audioInputPerMillion
        self.outputPerMillion = outputPerMillion
        self.audioOutputPerMillion = audioOutputPerMillion
        self.reasoningPerMillion = reasoningPerMillion
        self.perSecond = perSecond
    }

    var hasTokenRates: Bool { inputPerMillion != nil || audioInputPerMillion != nil || outputPerMillion != nil }

    /// Returns nil when tokens were used that this price cannot cover.
    public func cost(usage: TokenUsage, seconds: Double) -> Double? {
        if usage.total == 0 || !hasTokenRates {
            return perSecond.map { $0 * max(0, seconds) }
        }
        let audioIn = audioInputPerMillion ?? inputPerMillion
        let textIn = inputPerMillion ?? audioInputPerMillion
        let audioOut = audioOutputPerMillion ?? outputPerMillion
        let reasoning = reasoningPerMillion ?? outputPerMillion
        var total = 0.0
        for (tokens, rate) in [
            (usage.textInput, textIn), (usage.audioInput, audioIn), (usage.textOutput, outputPerMillion),
            (usage.audioOutput, audioOut), (usage.thoughts, reasoning),
        ] where tokens > 0 {
            guard let rate else { return nil }
            total += Double(tokens) * rate / 1_000_000
        }
        return total
    }

    /// Short human-readable rate list, e.g. "$3.00/M audio in · $0.75/M text in · $4.50/M out".
    public var summary: String {
        func rate(_ value: Double) -> String {
            value < 0.01 ? String(format: "$%.4f", value) : String(format: "$%.2f", value)
        }
        if !hasTokenRates, let perSecond { return "\(rate(perSecond * 60))/min" }
        var parts: [String] = []
        if let audioInputPerMillion, audioInputPerMillion != inputPerMillion {
            parts.append("\(rate(audioInputPerMillion))/M audio in")
            if let inputPerMillion { parts.append("\(rate(inputPerMillion))/M text in") }
        } else if let input = inputPerMillion ?? audioInputPerMillion {
            parts.append("\(rate(input))/M in")
        }
        if let outputPerMillion { parts.append("\(rate(outputPerMillion))/M out") }
        if let audioOutputPerMillion, audioOutputPerMillion != outputPerMillion {
            parts.append("\(rate(audioOutputPerMillion))/M audio out")
        }
        return parts.joined(separator: " · ")
    }
}

/// A price for one model, with where it came from.
public struct ResolvedPrice: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// The provider's per-minute rate entered in Settings.
        case custom
        /// The online price list, last fetched at the given time.
        case online(Date)
        /// Prices shipped with the app.
        case builtIn
    }

    public let price: ModelPrice
    public let source: Source

    public func cost(usage: TokenUsage, seconds: Double) -> Double? {
        price.cost(usage: usage, seconds: seconds)
    }
}

/// Model prices from LiteLLM's public price list, cached locally and refreshed daily,
/// with built-in prices for the Google AI Studio presets as an offline fallback.
public final class PriceCatalog: @unchecked Sendable {
    public static let sourceURL = URL(
        string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    public static let refreshInterval: TimeInterval = 24 * 60 * 60

    /// Google AI Studio prices, keyed like LiteLLM ("gemini/<model>").
    public static let builtIn: [String: ModelPrice] = [
        "gemini/gemini-3.5-flash-lite": ModelPrice(inputPerMillion: 0.30, outputPerMillion: 2.50),
        "gemini/gemini-3-flash-preview": ModelPrice(
            inputPerMillion: 0.50, audioInputPerMillion: 1.00, outputPerMillion: 3.00),
        "gemini/gemini-4-hydrogen": ModelPrice(inputPerMillion: 1.50, outputPerMillion: 7.50),
        "gemini/gemini-helium": ModelPrice(inputPerMillion: 1.50, outputPerMillion: 7.50),
        "gemini/gemini-live-1": ModelPrice(
            inputPerMillion: 0.75, audioInputPerMillion: 3.00, outputPerMillion: 4.50,
            audioOutputPerMillion: 12.00),
        "gemini/gemini-transcribe-live-1": ModelPrice(
            inputPerMillion: 2.50, audioInputPerMillion: 2.50, outputPerMillion: 15.00),
    ]

    private struct Cache: Codable {
        var fetchedAt: Date
        var etag: String?
        var prices: [String: ModelPrice]
    }

    private let cacheURL: URL?
    private let lock = NSLock()
    private var cache: Cache?

    public init(cacheURL: URL?) {
        self.cacheURL = cacheURL
        if let cacheURL, let data = try? Data(contentsOf: cacheURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            cache = try? decoder.decode(Cache.self, from: data)
        }
    }

    /// When the online price list was last fetched, if ever.
    public var updatedAt: Date? { lock.withLock { cache?.fetchedAt } }

    public var needsRefresh: Bool {
        guard let updatedAt else { return true }
        return Date().timeIntervalSince(updatedAt) > Self.refreshInterval
    }

    /// The provider's own per-minute rate wins, then the online list, then built-in prices.
    public func price(for model: String, provider: ProviderConfig) -> ResolvedPrice? {
        if let perMinute = provider.pricePerMinute {
            return ResolvedPrice(price: ModelPrice(perSecond: perMinute / 60), source: .custom)
        }
        let keys = Self.candidateKeys(model: model, provider: provider)
        let online = lock.withLock { cache }
        if let online, let price = keys.lazy.compactMap({ online.prices[$0] }).first {
            return ResolvedPrice(price: price, source: .online(online.fetchedAt))
        }
        if let price = keys.lazy.compactMap({ Self.builtIn[$0] }).first {
            return ResolvedPrice(price: price, source: .builtIn)
        }
        return nil
    }

    /// LiteLLM keys to try for a model. Only hosted providers with public prices match,
    /// so a self-hosted server reusing a hosted model ID is never priced as that service.
    static func candidateKeys(model: String, provider: ProviderConfig) -> [String] {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let host = URL(string: provider.baseURL)?.host?.lowercased() else { return [] }
        switch host {
        case "generativelanguage.googleapis.com" where provider.format == .gemini:
            return ["gemini/" + model]
        case "api.openai.com":
            return ["openai/" + model, model]
        case "api.groq.com":
            return ["groq/" + model]
        default:
            return []
        }
    }

    /// Downloads the price list unless it is fresh. Never sends audio, text or keys.
    public func refresh(session: URLSession = .shared, force: Bool = false) async throws {
        guard force || needsRefresh else { return }
        var request = URLRequest(url: Self.sourceURL, timeoutInterval: 30)
        request.httpShouldHandleCookies = false
        if let etag = lock.withLock({ cache?.etag }) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let updated: Cache
        switch http.statusCode {
        case 304:
            guard var current = lock.withLock({ cache }) else { throw URLError(.badServerResponse) }
            current.fetchedAt = Date()
            updated = current
        case 200..<300:
            let prices = try Self.parse(data)
            guard !prices.isEmpty else { throw URLError(.cannotParseResponse) }
            updated = Cache(fetchedAt: Date(), etag: http.value(forHTTPHeaderField: "ETag"), prices: prices)
        default:
            throw URLError(.badServerResponse)
        }
        lock.withLock { cache = updated }
        try save(updated)
    }

    /// Keeps only providers Sada can price, converting per-token USD into per-1M rates.
    static func parse(_ data: Data) throws -> [String: ModelPrice] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        var prices: [String: ModelPrice] = [:]
        for (key, value) in root {
            guard let entry = value as? [String: Any] else { continue }
            let provider = entry["litellm_provider"] as? String
            let keep =
                key.hasPrefix("gemini/") || key.hasPrefix("groq/") || key.hasPrefix("openai/")
                || (provider == "openai" && !key.contains("/"))
            guard keep else { continue }
            func perMillion(_ field: String) -> Double? {
                (entry[field] as? NSNumber).map { $0.doubleValue * 1_000_000 }.flatMap {
                    $0.isFinite && $0 >= 0 ? $0 : nil
                }
            }
            let price = ModelPrice(
                inputPerMillion: perMillion("input_cost_per_token"),
                audioInputPerMillion: perMillion("input_cost_per_audio_token"),
                outputPerMillion: perMillion("output_cost_per_token"),
                audioOutputPerMillion: perMillion("output_cost_per_audio_token"),
                reasoningPerMillion: perMillion("output_cost_per_reasoning_token"),
                perSecond: (entry["input_cost_per_second"] as? NSNumber)?.doubleValue
            )
            if price.hasTokenRates || price.perSecond != nil { prices[key] = price }
        }
        return prices
    }

    private func save(_ cache: Cache) throws {
        guard let cacheURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(cache).write(to: cacheURL, options: .atomic)
    }
}
