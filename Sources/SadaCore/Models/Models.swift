import Foundation

// MARK: - Gemini Model Catalog

public enum ThinkingConfigMode: String, Codable, Sendable, Equatable {
    /// Gemini 3 Flash / 3.5 Flash-Lite: uses `thinkingConfig: { "thinkingLevel": "MINIMAL" }`
    case minimalLevel
    /// Gemini 4 series (e.g. gemini-4-hydrogen): uses `thinkingConfig: { "thinkingLevel": "LOW" }`
    case lowLevel
    /// Gemini Helium and 2.5: uses `thinkingConfig: { "thinkingBudget": 0 }`
    case zeroBudget
    /// Custom or unknown model: omit `thinkingConfig` for widest compatibility
    case none
}

public struct GeminiModelSpec: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let badge: String?
    public let summary: String
    public let thinkingMode: ThinkingConfigMode

    public init(
        id: String,
        displayName: String,
        badge: String? = nil,
        summary: String,
        thinkingMode: ThinkingConfigMode
    ) {
        self.id = id
        self.displayName = displayName
        self.badge = badge
        self.summary = summary
        self.thinkingMode = thinkingMode
    }
}

/// Request settings for Google AI Studio models. Prices live in `PriceCatalog`.
public enum GeminiModelCatalog {
    public static let defaultModelId = "gemini-3.5-flash-lite"

    public static let heliumID = "gemini-helium"
    public static let liveID = "gemini-live-1"
    public static let transcribeLiveID = "gemini-transcribe-live-1"
    public static let liveIDs = [liveID, transcribeLiveID]
    public static let presetModelIDs = curatedModels.map(\.id) + [heliumID] + liveIDs

    public static let curatedModels: [GeminiModelSpec] = [
        GeminiModelSpec(
            id: "gemini-3.5-flash-lite",
            displayName: "Gemini 3.5 Flash-Lite",
            badge: "Recommended",
            summary: "Fastest & cheapest current AI Studio model for everyday dictation.",
            thinkingMode: .minimalLevel
        ),
        GeminiModelSpec(
            id: "gemini-3-flash-preview",
            displayName: "Gemini 3 Flash",
            badge: "Balanced",
            summary: "Stronger punctuation & cleanup for complex or accented speech.",
            thinkingMode: .minimalLevel
        ),
        GeminiModelSpec(
            id: "gemini-4-hydrogen",
            displayName: "Gemini 4 Hydrogen",
            badge: "High Accuracy",
            summary: "Frontier fast model for dense technical terms and multi-language speech.",
            thinkingMode: .lowLevel
        ),
    ]

    public static func spec(for modelId: String) -> GeminiModelSpec {
        let normalized = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let found = curatedModels.first(where: { $0.id == normalized }) {
            return found
        }
        return GeminiModelSpec(
            id: normalized.isEmpty ? defaultModelId : normalized,
            displayName: normalized.isEmpty ? "Gemini 3.5 Flash-Lite" : normalized,
            badge: "Custom",
            summary: "Custom Google AI Studio model ID.",
            thinkingMode: normalized == heliumID ? .zeroBudget : .none
        )
    }
}

// MARK: - Dictation Style

public enum DictationStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case clean
    case verbatim

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .clean: return "Clean"
        case .verbatim: return "Verbatim"
        }
    }

    public var description: String {
        switch self {
        case .clean:
            return "Removes filler words (um, uh), cleans self-corrections, and adds natural punctuation."
        case .verbatim:
            return "Transcribes spoken words faithfully with standard punctuation."
        }
    }
}

// MARK: - Transcript History Entry

public struct TranscriptEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let text: String
    public let wordCount: Int
    public let audioDurationSeconds: Double
    public let latencyMs: Int
    public let modelId: String
    public let textInputTokens: Int
    public let audioInputTokens: Int
    public let outputTokens: Int
    public let thoughtTokens: Int
    public let estimatedCostUSD: Double
    public let providerName: String?
    public let costUnavailable: Bool?
    public var modelLabel: String { "\(providerName ?? "Google AI Studio") · \(modelId)" }
    public var costLabel: String {
        costUnavailable == true ? "Price unavailable" : FlowFormatters.currency(estimatedCostUSD)
    }
    /// Human-readable model name, e.g. "gemini-transcribe-live-1" → "Gemini Transcribe Live 1".
    public var modelDisplayName: String { ModelNames.displayName(for: modelId) }

    public let targetAppName: String?
    public let style: DictationStyle
    /// Why transcription failed. Nil for a successful dictation.
    public let failureReason: String?
    /// Number of times a failed dictation has been retried.
    public let retryCount: Int?
    public var isFailed: Bool { failureReason != nil }

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        text: String,
        wordCount: Int? = nil,
        audioDurationSeconds: Double,
        latencyMs: Int,
        modelId: String,
        textInputTokens: Int,
        audioInputTokens: Int,
        outputTokens: Int,
        thoughtTokens: Int = 0,
        estimatedCostUSD: Double,
        providerName: String? = nil,
        costUnavailable: Bool? = nil,
        targetAppName: String? = nil,
        style: DictationStyle = .clean,
        failureReason: String? = nil,
        retryCount: Int? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.wordCount = wordCount ?? Self.countWords(in: text)
        self.audioDurationSeconds = audioDurationSeconds
        self.latencyMs = latencyMs
        self.modelId = modelId
        self.textInputTokens = textInputTokens
        self.audioInputTokens = audioInputTokens
        self.outputTokens = outputTokens
        self.thoughtTokens = thoughtTokens
        self.estimatedCostUSD = estimatedCostUSD
        self.providerName = providerName
        self.costUnavailable = costUnavailable
        self.targetAppName = targetAppName
        self.style = style
        self.failureReason = failureReason
        self.retryCount = retryCount
    }

    /// A dictation whose audio was kept so it can be transcribed again.
    public static func failed(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        reason: String,
        audioDurationSeconds: Double,
        modelId: String,
        providerName: String?,
        targetAppName: String?,
        style: DictationStyle,
        retryCount: Int = 0
    ) -> TranscriptEntry {
        TranscriptEntry(
            id: id, createdAt: createdAt, text: "", wordCount: 0,
            audioDurationSeconds: audioDurationSeconds, latencyMs: 0, modelId: modelId,
            textInputTokens: 0, audioInputTokens: 0, outputTokens: 0, estimatedCostUSD: 0,
            providerName: providerName, costUnavailable: false, targetAppName: targetAppName,
            style: style, failureReason: reason, retryCount: retryCount)
    }

    public var totalTokens: Int {
        textInputTokens + audioInputTokens + outputTokens + thoughtTokens
    }

    public static func countWords(in text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }
}

// MARK: - Usage & Credit Statistics

public struct UsageStats: Sendable, Equatable {
    public let totalWords: Int
    public let totalDictations: Int
    public let streakDays: Int
    public let totalCostUSD: Double
    public let todayWords: Int
    public let todayDictations: Int
    public let todayCostUSD: Double
    public let monthCostUSD: Double
    public let monthWords: Int
    public let totalAudioSeconds: Double
    public let totalInputTokens: Int
    public let totalAudioTokens: Int
    public let totalOutputTokens: Int
    public let averageLatencyMs: Int

    public static let empty = UsageStats(
        totalWords: 0,
        totalDictations: 0,
        streakDays: 0,
        totalCostUSD: 0,
        todayWords: 0,
        todayDictations: 0,
        todayCostUSD: 0,
        monthCostUSD: 0,
        monthWords: 0,
        totalAudioSeconds: 0,
        totalInputTokens: 0,
        totalAudioTokens: 0,
        totalOutputTokens: 0,
        averageLatencyMs: 0
    )

    public static func compute(
        from entries: [TranscriptEntry],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageStats {
        let entries = entries.filter { !$0.isFailed }
        guard !entries.isEmpty else { return .empty }

        let startOfToday = calendar.startOfDay(for: now)
        let monthComponents = calendar.dateComponents([.year, .month], from: now)
        let startOfMonth = calendar.date(from: monthComponents) ?? startOfToday

        var totalWords = 0
        var totalCost = 0.0
        var todayWords = 0
        var todayDictations = 0
        var todayCost = 0.0
        var monthCost = 0.0
        var monthWords = 0
        var totalAudio = 0.0
        var totalIn = 0
        var totalAudioTok = 0
        var totalOut = 0
        var totalLatency = 0
        var activeDays = Set<Date>()

        for entry in entries {
            totalWords += entry.wordCount
            totalCost += entry.estimatedCostUSD
            totalAudio += entry.audioDurationSeconds
            totalIn += entry.textInputTokens + entry.audioInputTokens
            totalAudioTok += entry.audioInputTokens
            totalOut += entry.outputTokens + entry.thoughtTokens
            totalLatency += entry.latencyMs

            let day = calendar.startOfDay(for: entry.createdAt)
            activeDays.insert(day)

            if day == startOfToday {
                todayWords += entry.wordCount
                todayDictations += 1
                todayCost += entry.estimatedCostUSD
            }

            if entry.createdAt >= startOfMonth {
                monthCost += entry.estimatedCostUSD
                monthWords += entry.wordCount
            }
        }

        // Streak counts consecutive days ending today (or yesterday if not yet dictated today).
        let streak = computeStreak(activeDays: activeDays, startOfToday: startOfToday, calendar: calendar)

        return UsageStats(
            totalWords: totalWords,
            totalDictations: entries.count,
            streakDays: streak,
            totalCostUSD: totalCost,
            todayWords: todayWords,
            todayDictations: todayDictations,
            todayCostUSD: todayCost,
            monthCostUSD: monthCost,
            monthWords: monthWords,
            totalAudioSeconds: totalAudio,
            totalInputTokens: totalIn,
            totalAudioTokens: totalAudioTok,
            totalOutputTokens: totalOut,
            averageLatencyMs: entries.isEmpty ? 0 : totalLatency / entries.count
        )
    }

    private static func computeStreak(
        activeDays: Set<Date>,
        startOfToday: Date,
        calendar: Calendar
    ) -> Int {
        guard !activeDays.isEmpty else { return 0 }

        var cursor: Date
        if activeDays.contains(startOfToday) {
            cursor = startOfToday
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
            activeDays.contains(yesterday)
        {
            cursor = yesterday
        } else {
            return 0
        }

        var count = 0
        while activeDays.contains(cursor) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else {
                break
            }
            cursor = previous
        }
        return count
    }
}

// MARK: - Formatting Helpers

public enum FlowFormatters {
    public static func compactWords(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 10_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        } else if count >= 1_000 {
            let formatted = String(format: "%.1fK", Double(count) / 1_000.0)
            return formatted.hasSuffix(".0K") ? String(formatted.dropLast(3)) + "K" : formatted
        }
        return "\(count)"
    }

    public static func currency(_ usd: Double) -> String {
        if usd <= 0 {
            return "$0.00"
        } else if usd < 0.0001 {
            return "<$0.0001"
        } else if usd < 0.01 {
            return String(format: "$%.4f", usd)
        } else if usd < 1.0 {
            return String(format: "$%.3f", usd)
        } else {
            return String(format: "$%.2f", usd)
        }
    }

    public static func compactTokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    public static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mma"
        formatter.amSymbol = "am"
        formatter.pmSymbol = "pm"
        return formatter.string(from: date)
    }

    public static func durationString(_ seconds: Double) -> String {
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return "\(mins)m \(secs)s"
    }
}

// MARK: - App Settings

public struct AppSettings: Codable, Sendable, Equatable {
    public var selectedModelId: String
    public var useCustomModel: Bool
    public var customModelId: String
    public var dictationStyle: DictationStyle
    public var autoPasteEnabled: Bool
    public var restoreClipboardAfterPaste: Bool
    // Optional backing field preserves settings files from earlier releases.
    private var muteDuringRecording: Bool?
    public var muteBackgroundAudio: Bool {
        get { muteDuringRecording ?? false }
        set { muteDuringRecording = newValue }
    }
    // Optional backing field preserves settings files from earlier releases.
    private var onlinePriceUpdates: Bool?
    /// Fetch LiteLLM's public price list once a day. Sends no audio, text or keys.
    public var updatePricesOnline: Bool {
        get { onlinePriceUpdates ?? true }
        set { onlinePriceUpdates = newValue }
    }
    public var playSoundCues: Bool
    public var showFloatingHUD: Bool
    public var monthlyBudgetUSD: Double
    public var customDictionary: [String]
    public var preferredInputDeviceUID: String?

    public init(
        selectedModelId: String = GeminiModelCatalog.defaultModelId,
        useCustomModel: Bool = false,
        customModelId: String = "",
        dictationStyle: DictationStyle = .clean,
        autoPasteEnabled: Bool = true,
        restoreClipboardAfterPaste: Bool = true,
        playSoundCues: Bool = true,
        showFloatingHUD: Bool = true,
        monthlyBudgetUSD: Double = 5.0,
        customDictionary: [String] = [],
        preferredInputDeviceUID: String? = nil
    ) {
        self.selectedModelId = selectedModelId
        self.useCustomModel = useCustomModel
        self.customModelId = customModelId
        self.dictationStyle = dictationStyle
        self.autoPasteEnabled = autoPasteEnabled
        self.restoreClipboardAfterPaste = restoreClipboardAfterPaste
        self.playSoundCues = playSoundCues
        self.showFloatingHUD = showFloatingHUD
        self.monthlyBudgetUSD = monthlyBudgetUSD
        self.customDictionary = customDictionary
        self.preferredInputDeviceUID = preferredInputDeviceUID
    }

    public var activeModelId: String {
        if useCustomModel {
            let trimmed = customModelId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return selectedModelId
    }

    public var activeModelSpec: GeminiModelSpec {
        GeminiModelCatalog.spec(for: activeModelId)
    }
}

// MARK: - Live Dictation State

public enum DictationPhase: Equatable, Sendable {
    case idle
    case recording(startedAt: Date)
    case transcribing(durationSeconds: Double)
    case completed(preview: String, autoPasted: Bool)
    case error(message: String)
}

extension Array where Element == TranscriptEntry {
    public var costSummary: String {
        let entries = filter { !$0.isFailed }
        let priced = entries.filter { $0.costUnavailable != true }
        if !entries.isEmpty && priced.isEmpty { return "N/A" }
        return FlowFormatters.currency(priced.reduce(0) { $0 + $1.estimatedCostUSD })
            + (priced.count < entries.count ? " + unknown" : "")
    }
}
