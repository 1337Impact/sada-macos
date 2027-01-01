import Foundation

public struct ProviderState: Codable, Equatable, Sendable {
    public var providers: [ProviderConfig] = []
    public var activeID: UUID?
    public var activeModel = ""
    fileprivate var geminiPresetVersion: Int? = 3

    public init() {}

    fileprivate var googleProvider: ProviderConfig? {
        providers.first { $0.format == .gemini && $0.baseURL == GeminiClient.defaultBaseURL.absoluteString }
    }
}

/// Fully local, crash-safe atomic JSON storage under `~/Library/Application Support/Sada/`.
/// No cloud sync, no login, no external dependencies.
public final class LocalStore: @unchecked Sendable {
    public let baseDirectory: URL

    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var historyURL: URL { baseDirectory.appendingPathComponent("history.json") }
    private var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    private var secretsURL: URL { baseDirectory.appendingPathComponent("secrets.json") }
    public var logURL: URL { baseDirectory.appendingPathComponent("debug.log") }

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.baseDirectory = appSupport.appendingPathComponent("Sada", isDirectory: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        ensureDirectoryExists()
    }

    // MARK: - History

    public func loadHistory() -> [TranscriptEntry] {
        guard let data = try? Data(contentsOf: historyURL),
            let entries = try? decoder.decode([TranscriptEntry].self, from: data)
        else {
            return []
        }
        return entries.sorted { $0.createdAt > $1.createdAt }
    }

    public func saveHistory(_ entries: [TranscriptEntry]) throws {
        ensureDirectoryExists()
        let data = try encoder.encode(entries)
        try data.write(to: historyURL, options: [.atomic])
    }

    // MARK: - Failed dictation audio

    private var failedAudioDirectory: URL {
        baseDirectory.appendingPathComponent("FailedAudio", isDirectory: true)
    }

    private func failedAudioURL(_ id: UUID) -> URL {
        failedAudioDirectory.appendingPathComponent(id.uuidString + ".wav")
    }

    /// Keeps a failed dictation's recording so it can be retried. Readable only by the user.
    public func saveFailedAudio(_ wav: Data, id: UUID) throws {
        try fileManager.createDirectory(
            at: failedAudioDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let url = failedAudioURL(id)
        try wav.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func loadFailedAudio(id: UUID) -> Data? {
        try? Data(contentsOf: failedAudioURL(id))
    }

    public func removeFailedAudio(id: UUID) {
        try? fileManager.removeItem(at: failedAudioURL(id))
    }

    /// Deletes recordings that no longer belong to a failed history entry.
    public func pruneFailedAudio(keeping ids: Set<UUID>) {
        guard
            let files = try? fileManager.contentsOfDirectory(at: failedAudioDirectory, includingPropertiesForKeys: nil)
        else { return }
        for file in files where !ids.contains(where: { $0.uuidString + ".wav" == file.lastPathComponent }) {
            try? fileManager.removeItem(at: file)
        }
    }

    // MARK: - Settings

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL),
            let settings = try? decoder.decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }
        return settings
    }

    public func saveSettings(_ settings: AppSettings) throws {
        ensureDirectoryExists()
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: [.atomic])
    }

    // MARK: - Providers

    private var providersURL: URL { baseDirectory.appendingPathComponent("providers.json") }

    public func loadProviders() throws -> ProviderState {
        if fileManager.fileExists(atPath: providersURL.path) {
            var state = try decoder.decode(ProviderState.self, from: Data(contentsOf: providersURL))
            // Apply each preset once, respecting models the user previously removed.
            if (state.geminiPresetVersion ?? 0) < 3 {
                var additions = [GeminiModelCatalog.transcribeLiveID]
                if (state.geminiPresetVersion ?? 0) < 2 { additions.insert(GeminiModelCatalog.liveID, at: 0) }
                if state.geminiPresetVersion == nil { additions.insert(GeminiModelCatalog.heliumID, at: 0) }
                for index in state.providers.indices {
                    let provider = state.providers[index]
                    guard provider.format == .gemini,
                        provider.baseURL == GeminiClient.defaultBaseURL.absoluteString
                    else { continue }
                    state.providers[index].models += additions.filter { !provider.models.contains($0) }
                }
                state.geminiPresetVersion = 3
                try saveProviders(state)
            }
            // Resume cleanup after a crash between committing the migration and unlinking the file.
            if fileManager.fileExists(atPath: secretsURL.path),
                let google = state.googleProvider,
                try providerKey(google.id) == legacyKey()
            {
                try fileManager.removeItem(at: secretsURL)
            }
            return state
        }
        guard fileManager.fileExists(atPath: secretsURL.path) else { return ProviderState() }
        let key = try legacyKey()
        var state = ProviderState()
        if !key.isEmpty {
            try configureGoogle(key: key, state: &state)
        }
        try fileManager.removeItem(at: secretsURL)
        return state
    }

    private func legacyKey() throws -> String {
        struct SecretsPayload: Decodable { let geminiAPIKey: String }
        return try decoder.decode(SecretsPayload.self, from: Data(contentsOf: secretsURL))
            .geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func saveProviders(_ state: ProviderState) throws {
        ensureDirectoryExists()
        try encoder.encode(state).write(to: providersURL, options: .atomic)
    }

    // Compatibility for the Gemini smoke test and UI test setup.
    public func loadAPIKey() -> String {
        guard let google = try? loadProviders().googleProvider else { return "" }
        return (try? providerKey(google.id)) ?? ""
    }

    public func saveAPIKey(_ apiKey: String) throws {
        var state = try loadProviders()
        try configureGoogle(key: apiKey.trimmingCharacters(in: .whitespacesAndNewlines), state: &state)
    }

    private func configureGoogle(key: String, state: inout ProviderState) throws {
        if let google = state.googleProvider {
            try saveProviderKey(key, id: google.id)
            return
        }
        guard !key.isEmpty else { return }
        let active = loadSettings().activeModelId
        var models = GeminiModelCatalog.presetModelIDs
        if !models.contains(active) { models.append(active) }
        let provider = ProviderConfig(
            name: "Google AI Studio", baseURL: GeminiClient.defaultBaseURL.absoluteString,
            format: .gemini, models: models)
        state.providers.append(provider)
        if state.activeID == nil {
            state.activeID = provider.id
            state.activeModel = active
        }
        // Only remove the old file once both the credential and its identifier are durable.
        try saveProviderKey(key, id: provider.id)
        do {
            try saveProviders(state)
        } catch {
            try? saveProviderKey("", id: provider.id)
            throw error
        }
    }

    // MARK: - Provider credentials

    private var keysDirectory: URL {
        baseDirectory.appendingPathComponent("ProviderKeys", isDirectory: true)
    }

    private func keyURL(_ id: UUID) -> URL {
        keysDirectory.appendingPathComponent(id.uuidString + ".key")
    }

    public func hasProviderKey(_ id: UUID) -> Bool {
        fileManager.fileExists(atPath: keyURL(id).path)
    }

    public func providerKey(_ id: UUID) throws -> String {
        guard hasProviderKey(id) else { return "" }
        return try String(contentsOf: keyURL(id), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func saveProviderKey(_ key: String, id: UUID) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = keyURL(id)
        if trimmed.isEmpty {
            if hasProviderKey(id) { try fileManager.removeItem(at: url) }
            return
        }
        try fileManager.createDirectory(
            at: keysDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keysDirectory.path)
        try Data(trimmed.utf8).write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: - Export

    public func exportHistoryAsPlainText(_ entries: [TranscriptEntry]) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short

        return entries.map { entry in
            if let reason = entry.failureReason {
                return "[\(formatter.string(from: entry.createdAt))] (Failed · \(entry.modelLabel))\n\(reason)"
            }
            let header =
                "[\(formatter.string(from: entry.createdAt))] (\(entry.wordCount) words · \(entry.modelLabel) · \(entry.costLabel))"
            return "\(header)\n\(entry.text)"
        }.joined(separator: "\n\n---\n\n")
    }

    public func exportHistoryAsJSON(_ entries: [TranscriptEntry]) throws -> Data {
        try encoder.encode(entries)
    }

    // MARK: - Local Diagnostic Log (Never logs secrets)

    public func appendLog(_ message: String) {
        ensureDirectoryExists()
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        if fileManager.fileExists(atPath: logURL.path) {
            // Keep log file lightweight (trim if > 64 KB)
            if let attrs = try? fileManager.attributesOfItem(atPath: logURL.path),
                let size = attrs[.size] as? Int, size > 65_536,
                let existing = try? Data(contentsOf: logURL)
            {
                let tail = existing.suffix(32_768)
                try? (tail + data).write(to: logURL, options: [.atomic])
                return
            }
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: logURL, options: [.atomic])
        }
    }

    // MARK: - Helpers

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path)
        }
    }
}
