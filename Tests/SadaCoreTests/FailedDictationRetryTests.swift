import XCTest

@testable import SadaCore

private final class RetryRecorder: AudioRecording, @unchecked Sendable {
    var onAudioLevel: (@Sendable (Float) -> Void)?
    var onCaptureFailure: (@Sendable () -> Void)?
    var onMaxDurationReached: (@Sendable () -> Void)?
    var nextAudio: RecordedAudio?

    func startStreaming(preferredDeviceUID: String?, sampleRate: Int, onPCM: @escaping @Sendable (Data) -> Void) throws
    {}
    func start(preferredDeviceUID: String?) throws {}
    func stop() -> RecordedAudio? { nextAudio }
    func cancel() {}
}

/// Answers each request with the next queued response: (status, body).
private final class ScriptedProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [(Int, String)] = []
    nonisolated(unsafe) static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requestCount += 1
        let (status, body) = Self.responses.isEmpty ? (500, "{}") : Self.responses.removeFirst()
        let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class FailedDictationRetryTests: XCTestCase {
    private static let noCredits = #"{"error":{"code":402,"message":"Your prepayment credits are depleted."}}"#
    private static let success = """
        {"candidates":[{"content":{"parts":[{"text":"Recovered dictation text."}]}}],
         "usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":4}}
        """

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testFailedDictationIsKeptAndCanBeRetriedRepeatedly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sada-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(baseDirectory: dir)
        try store.saveAPIKey("AIzaRetryKey")

        ScriptedProtocol.requestCount = 0
        ScriptedProtocol.responses = [(402, Self.noCredits), (402, Self.noCredits), (200, Self.success)]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedProtocol.self]
        let recorder = RetryRecorder()
        let pcm = Data(
            (0..<32_000).flatMap { i -> [UInt8] in
                let sample = Int16(sin(Double(i) / 8) * 8000)
                return [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)]
            })
        recorder.nextAudio = RecordedAudio(
            wavData: WAVEncoder.encodePCM16ToWAV(pcmData: pcm),
            durationSeconds: 2, peakRMS: 0.2)
        let coordinator = DictationCoordinator(
            store: store, geminiClient: GeminiClient(session: URLSession(configuration: config)),
            audioRecorder: recorder,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false)
        coordinator.settings.playSoundCues = false
        coordinator.settings.autoPasteEnabled = false

        // 1. The first attempt fails: the dictation stays in history with the provider's reason.
        coordinator.toggleManualRecording()
        coordinator.toggleManualRecording()
        try await waitUntil { !coordinator.history.isEmpty }
        let failed = try XCTUnwrap(coordinator.history.first)
        XCTAssertTrue(failed.isFailed)
        XCTAssertTrue(failed.failureReason?.contains("credits are depleted") == true, failed.failureReason ?? "")
        XCTAssertNotNil(store.loadFailedAudio(id: failed.id))
        XCTAssertEqual(coordinator.stats.totalDictations, 0)
        XCTAssertEqual(store.loadHistory().first?.isFailed, true)

        // 2. A retry that fails again keeps the entry and counts the attempt.
        coordinator.retryEntry(failed)
        XCTAssertTrue(coordinator.retryingEntryIDs.contains(failed.id))
        try await waitUntil { coordinator.retryingEntryIDs.isEmpty }
        let again = try XCTUnwrap(coordinator.history.first)
        XCTAssertEqual(again.id, failed.id)
        XCTAssertTrue(again.isFailed)
        XCTAssertEqual(again.retryCount, 1)

        // 3. The next retry succeeds in place and drops the saved recording.
        coordinator.retryEntry(again)
        try await waitUntil { coordinator.retryingEntryIDs.isEmpty }
        let recovered = try XCTUnwrap(coordinator.history.first)
        XCTAssertEqual(coordinator.history.count, 1)
        XCTAssertEqual(recovered.id, failed.id)
        XCTAssertEqual(recovered.createdAt, failed.createdAt)
        XCTAssertFalse(recovered.isFailed)
        XCTAssertEqual(recovered.text, "Recovered dictation text.")
        XCTAssertNil(store.loadFailedAudio(id: failed.id))
        XCTAssertEqual(coordinator.stats.totalDictations, 1)
        XCTAssertEqual(ScriptedProtocol.requestCount, 3)
    }

    func testDeletingFailedEntryRemovesItsRecording() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sada-retry-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(baseDirectory: dir)
        let entry = TranscriptEntry.failed(
            reason: "Boom", audioDurationSeconds: 1, modelId: "m",
            providerName: nil, targetAppName: nil, style: .clean)
        try store.saveHistory([entry])
        try store.saveFailedAudio(Data("RIFF".utf8), id: entry.id)
        try store.saveFailedAudio(Data("RIFF".utf8), id: UUID())  // orphan, pruned at launch
        let coordinator = DictationCoordinator(
            store: store, audioRecorder: RetryRecorder(),
            startMonitoringImmediately: false)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("FailedAudio").path)
        XCTAssertEqual(files, [entry.id.uuidString + ".wav"])
        coordinator.deleteEntry(entry)
        XCTAssertNil(store.loadFailedAudio(id: entry.id))
    }

    func testResampleAndProviderErrorDetail() {
        let pcm = Data(repeating: 0, count: 48_000)  // 1 s at 24 kHz
        XCTAssertEqual(WAVEncoder.resamplePCM16(pcm, from: 24_000, to: 16_000).count, 32_000)
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: pcm, sampleRate: 24_000)
        XCTAssertEqual(WAVEncoder.sampleRate(ofWAV: wav), 24_000)
        XCTAssertEqual(ProviderClient.errorDetail(Data(Self.noCredits.utf8)), "Your prepayment credits are depleted.")
        XCTAssertEqual(
            ProviderClient.errorDetail(Data(#"{"detail":"Insufficient balance"}"#.utf8)), "Insufficient balance")
        XCTAssertNil(ProviderClient.errorDetail(Data("<html>".utf8)))
    }
}
