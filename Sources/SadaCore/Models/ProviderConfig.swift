import Foundation

public enum ProviderFormat: String, Codable, CaseIterable, Sendable {
    case gemini, transcription, chat, realtime, realtime16k

    public var isRealtime: Bool { self == .realtime || self == .realtime16k }
}

public struct ProviderConfig: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var baseURL: String
    public var format: ProviderFormat
    public var models: [String]
    public var pricePerMinute: Double?
    /// Nil disables warmup, including for providers saved before this setting existed.
    public var warmupPath: String?

    public init(
        id: UUID = UUID(), name: String, baseURL: String, format: ProviderFormat,
        models: [String], pricePerMinute: Double? = nil, warmupPath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.format = format
        self.models = models
        self.pricePerMinute = pricePerMinute
        self.warmupPath = warmupPath
    }

    public func usesRealtime(_ model: String) -> Bool {
        format.isRealtime || (format == .gemini && GeminiModelCatalog.liveIDs.contains(model))
    }
}
