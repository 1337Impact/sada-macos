import Foundation

public enum ModelNames {
    private static let uppercaseTokens: Set<String> = ["gpt", "tts", "stt", "asr", "ai", "api", "hd"]

    /// Turns a model key into a readable name. Curated Gemini models use their catalog name;
    /// anything else is prettified from its ID ("gpt-4o-mini-transcribe" → "GPT-4o Mini Transcribe").
    public static func displayName(for modelId: String) -> String {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        if let curated = GeminiModelCatalog.curatedModels.first(where: { $0.id == trimmed }) {
            return curated.displayName
        }
        // Drop "models/" or "vendor/" prefixes.
        let key = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let tokens = key.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        guard !tokens.isEmpty else { return trimmed }

        var words: [String] = []
        for token in tokens {
            let lower = token.lowercased()
            let word: String
            if uppercaseTokens.contains(lower) {
                word = lower.uppercased()
            } else if lower.first?.isNumber == true || (lower.first == "v" && lower.dropFirst().first?.isNumber == true)
            {
                word = lower  // "4o", "3.5", "v3"
            } else {
                word = lower.prefix(1).uppercased() + lower.dropFirst()
            }
            // Keep version numbers attached to GPT: "GPT-4o".
            if words.last == "GPT", word.first?.isNumber == true {
                words[words.count - 1] += "-" + word
            } else {
                words.append(word)
            }
        }
        return words.joined(separator: " ")
    }
}
