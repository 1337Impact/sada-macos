import XCTest

@testable import SadaCore

@MainActor
final class DictationCoordinatorTests: XCTestCase {
    func testCoordinatorManagesDictionarySettingsAndHistory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-coord-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = LocalStore(baseDirectory: tempDir)
        let entry = TranscriptEntry(
            text: "Hello from Sada dictation test.",
            audioDurationSeconds: 2.5,
            latencyMs: 410,
            modelId: "gemini-3.5-flash-lite",
            textInputTokens: 60,
            audioInputTokens: 63,
            outputTokens: 6,
            estimatedCostUSD: 0.0000519
        )
        try store.saveHistory([entry])

        let coordinator = DictationCoordinator(
            store: store,
            startMonitoringImmediately: false
        )

        XCTAssertEqual(coordinator.history.count, 1)
        XCTAssertEqual(coordinator.stats.totalWords, 5)
        XCTAssertEqual(coordinator.stats.totalDictations, 1)
        XCTAssertFalse(coordinator.hasActiveModel)

        // Dictionary deduplication (case-insensitive)
        coordinator.addDictionaryTerm("Supabase")
        coordinator.addDictionaryTerm("supabase")
        coordinator.addDictionaryTerm("  Kubernetes  ")
        XCTAssertEqual(coordinator.settings.customDictionary, ["Supabase", "Kubernetes"])

        coordinator.removeDictionaryTerm("Supabase")
        XCTAssertEqual(coordinator.settings.customDictionary, ["Kubernetes"])

        // Delete history entry recalculates stats
        coordinator.deleteEntry(entry)
        XCTAssertTrue(coordinator.history.isEmpty)
        XCTAssertEqual(coordinator.stats.totalWords, 0)
        XCTAssertEqual(coordinator.stats.totalCostUSD, 0)

        let remote = ProviderConfig(
            name: "Remote", baseURL: "https://example.com/v1",
            format: .transcription, models: ["whisper", "second"])
        try coordinator.saveProvider(remote, key: "test-key")
        XCTAssertEqual(coordinator.activeModel, "whisper")
        let local = ProviderConfig(
            name: "Local", baseURL: "http://localhost:8000/v1",
            format: .chat, models: ["whisper"])
        try coordinator.saveProvider(local, key: "")
        XCTAssertEqual(coordinator.activeProvider, remote)
        try coordinator.select(provider: local, model: "whisper")
        XCTAssertEqual(try store.loadProviders().activeID, local.id)
        XCTAssertThrowsError(try coordinator.select(provider: local, model: "second"))
        var edited = remote
        edited.baseURL = "https://other.example/v1"
        XCTAssertThrowsError(try coordinator.saveProvider(edited, key: ""))
        XCTAssertEqual(try store.providerKey(remote.id), "test-key")
        try coordinator.saveProvider(edited, key: "new-secret")
        XCTAssertEqual(try store.providerKey(remote.id), "")
        try coordinator.removeProvider(local)
        XCTAssertFalse(coordinator.hasActiveModel)
        XCTAssertNil(try store.loadProviders().activeID)
    }

    func testDurationTimerAdvancesElapsedRecordingSeconds() async {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-timer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = LocalStore(baseDirectory: tempDir)
        let coordinator = DictationCoordinator(store: store, startMonitoringImmediately: false)

        let startedAt = Date().addingTimeInterval(-0.25)
        coordinator.startDurationTimer(from: startedAt)
        try? await Task.sleep(nanoseconds: 160_000_000)

        XCTAssertGreaterThan(coordinator.activeRecordingSeconds, 0.30)

        coordinator.stopDurationTimer()
        XCTAssertEqual(coordinator.activeRecordingSeconds, 0)
    }
}

extension DictationCoordinatorTests {
    func testLocalCredentialChangesAndProviderIsolation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(baseDirectory: dir)
        try store.saveAPIKey("initial")
        let coordinator = DictationCoordinator(store: store, startMonitoringImmediately: false)
        var google = try XCTUnwrap(coordinator.activeProvider)
        try coordinator.select(provider: google, model: google.models[1])
        google.name = "Renamed"
        try coordinator.saveProvider(google, key: "")

        // Change the backing test credential to distinguish a fresh read from a cached one.
        try store.saveProviderKey("first-use", id: google.id)
        let first = try await coordinator.credential(for: google)
        XCTAssertEqual(first, "first-use")
        try store.saveProviderKey("external-change", id: google.id)
        try coordinator.select(provider: google, model: google.models[0])
        let repeated = try await coordinator.credential(for: google)
        XCTAssertEqual(repeated, "external-change")

        let local = ProviderConfig(
            name: "Local", baseURL: "http://localhost:1234/v1",
            format: .transcription, models: ["whisper"])
        try coordinator.saveProvider(local, key: "")
        try coordinator.select(provider: local, model: "whisper")
        let anonymous = try await coordinator.credential(for: local)
        XCTAssertEqual(anonymous, "")
        try coordinator.select(provider: google, model: google.models[0])
        let refreshed = try await coordinator.credential(for: google)
        XCTAssertEqual(refreshed, "external-change")
        try coordinator.saveProvider(google, key: "replacement")
        let replaced = try await coordinator.credential(for: google)
        XCTAssertEqual(replaced, "replacement")
        try coordinator.removeProvider(google)
        do {
            _ = try await coordinator.credential(for: google)
            XCTFail("Deleted provider must not retain a local credential")
        } catch {
            XCTAssertTrue(try store.providerKey(google.id).isEmpty)
        }
    }
}
