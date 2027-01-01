import XCTest

@testable import SadaCore

final class UsageStatsAndStoreTests: XCTestCase {
    func testUsageStatsComputesWordsCostAndStreak() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!

        let now = Date(timeIntervalSince1970: 1_797_436_800)  // Dec 16, 2026 16:00 UTC
        let yesterday = cal.date(byAdding: .day, value: -1, to: now)!
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: now)!
        let fiveDaysAgo = cal.date(byAdding: .day, value: -5, to: now)!

        let entries = [
            TranscriptEntry(
                createdAt: now,
                text: "One two three four",
                audioDurationSeconds: 2.0,
                latencyMs: 400,
                modelId: "gemini-3.5-flash-lite",
                textInputTokens: 60,
                audioInputTokens: 50,
                outputTokens: 6,
                estimatedCostUSD: 0.0002
            ),
            TranscriptEntry(
                createdAt: yesterday,
                text: "Five six",
                audioDurationSeconds: 1.5,
                latencyMs: 600,
                modelId: "gemini-3.5-flash-lite",
                textInputTokens: 60,
                audioInputTokens: 40,
                outputTokens: 3,
                estimatedCostUSD: 0.0001
            ),
            TranscriptEntry(
                createdAt: twoDaysAgo,
                text: "Seven eight nine",
                audioDurationSeconds: 3.0,
                latencyMs: 500,
                modelId: "gemini-3.5-flash-lite",
                textInputTokens: 60,
                audioInputTokens: 75,
                outputTokens: 5,
                estimatedCostUSD: 0.0003
            ),
            // Gap of 2 days -> should NOT extend streak past 3
            TranscriptEntry(
                createdAt: fiveDaysAgo,
                text: "Older entry",
                audioDurationSeconds: 1.0,
                latencyMs: 500,
                modelId: "gemini-3.5-flash-lite",
                textInputTokens: 50,
                audioInputTokens: 25,
                outputTokens: 2,
                estimatedCostUSD: 0.0001
            ),
        ]

        let stats = UsageStats.compute(from: entries, now: now, calendar: cal)
        XCTAssertEqual(stats.totalWords, 11)
        XCTAssertEqual(stats.totalDictations, 4)
        XCTAssertEqual(stats.streakDays, 3)
        XCTAssertEqual(stats.todayWords, 4)
        XCTAssertEqual(stats.todayDictations, 1)
        XCTAssertEqual(stats.totalCostUSD, 0.0007, accuracy: 0.000001)
        XCTAssertEqual(stats.averageLatencyMs, 500)
    }

    func testFormattersOutputCleanStrings() {
        XCTAssertEqual(FlowFormatters.compactWords(0), "0")
        XCTAssertEqual(FlowFormatters.compactWords(842), "842")
        XCTAssertEqual(FlowFormatters.compactWords(1_000), "1K")
        XCTAssertEqual(FlowFormatters.compactWords(26_700), "26.7K")
        XCTAssertEqual(FlowFormatters.currency(0), "$0.00")
        XCTAssertEqual(FlowFormatters.currency(0.00005), "<$0.0001")
        XCTAssertEqual(FlowFormatters.currency(0.0042), "$0.0042")
        XCTAssertEqual(FlowFormatters.currency(0.125), "$0.125")
        XCTAssertEqual(FlowFormatters.currency(4.5), "$4.50")
    }

    func testLocalStorePersistsHistorySettingsAndRestrictedAPIKey() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = LocalStore(baseDirectory: tempDir)

        var settings = AppSettings()
        settings.selectedModelId = "gemini-2.5-flash-lite"
        settings.customDictionary = ["Sada", "TypeScript"]
        try store.saveSettings(settings)

        let reloadedSettings = store.loadSettings()
        XCTAssertEqual(reloadedSettings, settings)

        try store.saveAPIKey("AIzaLocalTestSecret")
        XCTAssertEqual(store.loadAPIKey(), "AIzaLocalTestSecret")

        let reopened = LocalStore(baseDirectory: tempDir)
        let id = try XCTUnwrap(reopened.loadProviders().activeID)
        XCTAssertEqual(try reopened.providerKey(id), "AIzaLocalTestSecret")
        let directory = tempDir.appendingPathComponent("ProviderKeys")
        let keyFile = directory.appendingPathComponent(id.uuidString + ".key")
        let files = FileManager.default
        XCTAssertEqual(try files.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try files.attributesOfItem(atPath: keyFile.path)[.posixPermissions] as? Int, 0o600)
        let metadata = try String(contentsOf: tempDir.appendingPathComponent("providers.json"), encoding: .utf8)
        XCTAssertFalse(metadata.contains("AIzaLocalTestSecret"))
        try reopened.saveProviderKey("", id: id)
        XCTAssertFalse(store.hasProviderKey(id))

        let entry = TranscriptEntry(
            text: "Testing local persistence.",
            audioDurationSeconds: 2.2,
            latencyMs: 380,
            modelId: "gemini-3.5-flash-lite",
            textInputTokens: 65,
            audioInputTokens: 55,
            outputTokens: 5,
            estimatedCostUSD: 0.00005
        )
        try store.saveHistory([entry])
        let loaded = store.loadHistory()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.text, "Testing local persistence.")

        let txt = store.exportHistoryAsPlainText(loaded)
        XCTAssertTrue(txt.contains("Testing local persistence."))
    }

    func testLegacySecretsMigrateToProviderAndSettingsModel() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let store = LocalStore(baseDirectory: tempDir)
        var settings = AppSettings()
        settings.selectedModelId = "legacy-custom-model"
        try store.saveSettings(settings)
        let legacy = tempDir.appendingPathComponent("secrets.json")
        try Data("{\"geminiAPIKey\":\" old-secret \"}".utf8).write(to: legacy)

        let state = try store.loadProviders()
        XCTAssertEqual(state.providers.count, 1)
        let google = try XCTUnwrap(state.providers.first)
        XCTAssertEqual(google.format, .gemini)
        XCTAssertEqual(google.baseURL, GeminiClient.defaultBaseURL.absoluteString)
        XCTAssertTrue(google.models.contains("legacy-custom-model"))
        XCTAssertEqual(state.activeID, google.id)
        XCTAssertEqual(state.activeModel, "legacy-custom-model")
        XCTAssertEqual(try store.providerKey(google.id), "old-secret")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testMalformedLegacySecretsRemainAvailableForRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-bad-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let store = LocalStore(baseDirectory: tempDir)
        let legacy = tempDir.appendingPathComponent("secrets.json")
        let brokenData = Data("not-json".utf8)
        try brokenData.write(to: legacy)

        XCTAssertThrowsError(try store.loadProviders())
        XCTAssertEqual(try Data(contentsOf: legacy), brokenData)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("providers.json").path))
    }
}

extension UsageStatsAndStoreTests {
    func testGeminiPresetAddsHeliumOnceWithoutChangingSelection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(baseDirectory: dir)
        try store.saveAPIKey("test")
        var state = try store.loadProviders()
        XCTAssertTrue(state.providers[0].models.contains("gemini-helium"))
        let active = state.activeModel
        let id = state.activeID
        state.providers[0].models = [active, "custom"]
        state.providers.append(
            ProviderConfig(
                name: "Other", baseURL: "https://example.org/v1",
                format: .gemini, models: ["custom"]))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        old.removeValue(forKey: "geminiPresetVersion")
        try JSONSerialization.data(withJSONObject: old).write(to: dir.appendingPathComponent("providers.json"))
        let upgraded = try store.loadProviders()
        XCTAssertEqual(upgraded.activeID, id)
        XCTAssertEqual(upgraded.activeModel, active)
        XCTAssertEqual(
            upgraded.providers[0].models,
            [active, "custom", "gemini-helium", "gemini-live-1", "gemini-transcribe-live-1"])
        XCTAssertEqual(upgraded.providers[1].models, ["custom"])
        XCTAssertEqual(try store.loadProviders(), upgraded)
        try store.saveProviders(state)
        XCTAssertEqual(try store.loadProviders(), state)
    }
}
