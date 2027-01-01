import Foundation

public struct TranscriptionResponse: Equatable, Sendable {
    public let text: String
    public let modelId: String
    public let latencyMs: Int
    public let textInputTokens: Int
    public let audioInputTokens: Int
    /// Text output tokens.
    public let outputTokens: Int
    public let thoughtTokens: Int
    public let audioOutputTokens: Int

    public init(
        text: String,
        modelId: String,
        latencyMs: Int,
        textInputTokens: Int,
        audioInputTokens: Int,
        outputTokens: Int,
        thoughtTokens: Int,
        audioOutputTokens: Int = 0
    ) {
        self.text = text
        self.modelId = modelId
        self.latencyMs = latencyMs
        self.textInputTokens = textInputTokens
        self.audioInputTokens = audioInputTokens
        self.outputTokens = outputTokens
        self.thoughtTokens = thoughtTokens
        self.audioOutputTokens = audioOutputTokens
    }

    public var usage: TokenUsage {
        TokenUsage(
            textInput: textInputTokens, audioInput: audioInputTokens, textOutput: outputTokens,
            audioOutput: audioOutputTokens, thoughts: thoughtTokens)
    }
}

public struct ModelConnectionCheck: Equatable, Sendable {
    public let modelId: String
    public let displayName: String
    public let latencyMs: Int

    public init(modelId: String, displayName: String, latencyMs: Int) {
        self.modelId = modelId
        self.displayName = displayName
        self.latencyMs = latencyMs
    }
}
