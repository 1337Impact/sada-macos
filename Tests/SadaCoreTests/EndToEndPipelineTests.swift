import AppKit
import XCTest

@testable import SadaCore

private final class FakeAudioRecorder: AudioRecording, @unchecked Sendable {
    var onAudioLevel: (@Sendable (Float) -> Void)?
    var onCaptureFailure: (@Sendable () -> Void)?
    var onMaxDurationReached: (@Sendable () -> Void)?

    var failStart = false
    var startCount = 0
    var stopCount = 0
    var cancelCount = 0
    var nextAudio: RecordedAudio?
    var sink: (@Sendable (Data) -> Void)?
    var rate = 0

    func startStreaming(preferredDeviceUID: String?, sampleRate: Int, onPCM: @escaping @Sendable (Data) -> Void) throws
    {
        try start(preferredDeviceUID: preferredDeviceUID)
        sink = onPCM
        rate = sampleRate
    }

    func start(preferredDeviceUID: String?) throws {
        startCount += 1
        if failStart { throw AudioRecorderError.noAudioCaptured }
    }

    func emitLevel(_ level: Float) {
        onAudioLevel?(level)
    }

    func stop() -> RecordedAudio? {
        stopCount += 1
        return nextAudio
    }

    func cancel() {
        cancelCount += 1
    }
}

private final class E2EMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responseText = "Hello from end to end dictation."
    nonisolated(unsafe) static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        let body = """
            {
              "candidates": [{ "content": { "parts": [{ "text": "\(Self.responseText)" }] } }],
              "usageMetadata": {
                "promptTokenCount": 200,
                "candidatesTokenCount": 12,
                "thoughtsTokenCount": 0,
                "promptTokensDetails": [
                  { "modality": "TEXT", "tokenCount": 75 },
                  { "modality": "AUDIO", "tokenCount": 125 }
                ]
              }
            }
            """
        let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class EndToEndPipelineTests: XCTestCase {
    @MainActor private final class TestMute: RecordingOutputMuting {
        var active = false
        func begin() { active = true }
        func end() { active = false }
    }

    func testMuteLifetime() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(baseDirectory: dir)
        try store.saveAPIKey("test")
        let recorder = FakeAudioRecorder()
        let mute = TestMute()
        let coordinator = DictationCoordinator(
            store: store, geminiClient: makeMockClient(),
            audioRecorder: recorder, outputMute: mute,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false)
        coordinator.settings.playSoundCues = false
        coordinator.toggleManualRecording()
        XCTAssertFalse(mute.active)
        coordinator.cancelCurrentRecording()
        coordinator.settings.muteBackgroundAudio = true
        coordinator.toggleManualRecording()
        XCTAssertTrue(mute.active)
        coordinator.cancelCurrentRecording()
        XCTAssertFalse(mute.active)
        recorder.nextAudio = makeSampleRecordedAudio(durationSeconds: 0.01)
        coordinator.toggleManualRecording()
        XCTAssertTrue(mute.active)
        coordinator.toggleManualRecording()
        XCTAssertFalse(mute.active)
        coordinator.toggleManualRecording()
        XCTAssertTrue(mute.active)
        recorder.onCaptureFailure?()
        await Task.yield()
        XCTAssertFalse(mute.active)
        recorder.failStart = true
        coordinator.toggleManualRecording()
        XCTAssertFalse(mute.active)
        XCTAssertEqual(recorder.startCount, 5)
    }

    private func makeMockClient() -> GeminiClient {
        E2EMockURLProtocol.requestCount = 0
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [E2EMockURLProtocol.self]
        return GeminiClient(session: URLSession(configuration: config))
    }

    private func makeSampleRecordedAudio(durationSeconds: Double = 2.0, peakRMS: Float = 0.15) -> RecordedAudio {
        let pcm = Data(repeating: 42, count: Int(durationSeconds * 16_000) * 2)
        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: pcm)
        return RecordedAudio(wavData: wav, durationSeconds: durationSeconds, peakRMS: peakRMS)
    }

    func testFullPipelineStartTickWaveformStopTranscribePersist() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = LocalStore(baseDirectory: tempDir)
        try store.saveAPIKey("AIzaE2ETestKey")

        let fakeRecorder = FakeAudioRecorder()
        fakeRecorder.nextAudio = makeSampleRecordedAudio()

        let coordinator = DictationCoordinator(
            store: store,
            geminiClient: makeMockClient(),
            audioRecorder: fakeRecorder,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false
        )
        coordinator.settings.playSoundCues = false
        coordinator.settings.autoPasteEnabled = false

        // 1. Start recording
        coordinator.toggleManualRecording()
        if case .recording = coordinator.phase {
            // Expected
        } else {
            XCTFail("Expected .recording phase, got \(coordinator.phase)")
        }

        let current = try XCTUnwrap(coordinator.activeProvider)
        XCTAssertThrowsError(try coordinator.removeProvider(current))
        XCTAssertThrowsError(try coordinator.select(provider: current, model: current.models.last!))
        XCTAssertThrowsError(try coordinator.saveProvider(current, key: "changed"))
        XCTAssertEqual(try store.providerKey(current.id), "AIzaE2ETestKey")

        // 2. Emit live waveform level and let timer tick
        fakeRecorder.emitLevel(0.85)
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertGreaterThan(coordinator.activeRecordingSeconds, 0.10)
        XCTAssertGreaterThan(coordinator.audioLevel, 0.5)

        // 3. Stop recording -> transcribe -> persist
        coordinator.toggleManualRecording()
        try await Task.sleep(nanoseconds: 180_000_000)

        XCTAssertEqual(E2EMockURLProtocol.requestCount, 1)
        XCTAssertEqual(coordinator.history.count, 1)
        XCTAssertEqual(coordinator.history.first?.text, "Hello from end to end dictation.")
        XCTAssertEqual(coordinator.stats.totalWords, 6)
        XCTAssertEqual(coordinator.stats.streakDays, 1)
        XCTAssertGreaterThan(coordinator.stats.totalCostUSD, 0)
        XCTAssertNil(coordinator.lastErrorMessage)

        // 4. Consecutive 2nd dictation works cleanly too
        E2EMockURLProtocol.responseText = "Second consecutive dictation works."
        coordinator.toggleManualRecording()
        try await Task.sleep(nanoseconds: 100_000_000)
        coordinator.toggleManualRecording()
        try await Task.sleep(nanoseconds: 180_000_000)

        XCTAssertEqual(E2EMockURLProtocol.requestCount, 2)
        XCTAssertEqual(coordinator.history.count, 2)
        XCTAssertEqual(coordinator.history.first?.text, "Second consecutive dictation works.")
        XCTAssertEqual(coordinator.stats.totalWords, 10)
    }

    func testEmptyAudioSurfacesClearErrorWithoutCallingAPI() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-e2e-empty-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = LocalStore(baseDirectory: tempDir)
        try store.saveAPIKey("AIzaE2ETestKey")

        let fakeRecorder = FakeAudioRecorder()
        fakeRecorder.nextAudio = nil

        let coordinator = DictationCoordinator(
            store: store,
            geminiClient: makeMockClient(),
            audioRecorder: fakeRecorder,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false
        )
        coordinator.settings.playSoundCues = false

        coordinator.toggleManualRecording()
        coordinator.toggleManualRecording()

        XCTAssertEqual(E2EMockURLProtocol.requestCount, 0)
        XCTAssertNotNil(coordinator.lastErrorMessage)
        XCTAssertTrue(coordinator.lastErrorMessage?.contains("No audio captured") == true)
    }

    func testExtractPCMDataHandlesAppleFLLRPaddingChunk() {
        // Construct a RIFF/WAVE file with a "FLLR" chunk before "data" (just like AVAudioRecorder writes)
        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        wav.append(contentsOf: [0, 0, 0, 0])  // placeholder
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8))
        wav.append(contentsOf: [16, 0, 0, 0])
        wav.append(Data(repeating: 0, count: 16))
        // FLLR chunk (12 bytes payload)
        wav.append(contentsOf: Array("FLLR".utf8))
        wav.append(contentsOf: [12, 0, 0, 0])
        wav.append(Data(repeating: 0xAA, count: 12))
        // data chunk (8 bytes payload)
        let expectedPCM = Data([1, 2, 3, 4, 5, 6, 7, 8])
        wav.append(contentsOf: Array("data".utf8))
        wav.append(contentsOf: [8, 0, 0, 0])
        wav.append(expectedPCM)

        let extracted = AudioRecorder.extractPCMData(fromWAV: wav)
        XCTAssertEqual(extracted, expectedPCM)
    }
}

private final class PendingWarmupProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started: XCTestExpectation?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.url?.path, "/warmup")
        Self.started?.fulfill()
        // Leave the response pending until the test invalidates the session.
    }
    override func stopLoading() {}
}

extension EndToEndPipelineTests {
    func testWarmupStartsDuringRecordingAndDoesNotGateTranscription() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalStore(baseDirectory: directory)
        try store.saveAPIKey("example")
        let recorder = FakeAudioRecorder()
        recorder.nextAudio = makeSampleRecordedAudio()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWarmupProtocol.self]
        let session = URLSession(configuration: config)
        let started = expectation(description: "Warmup started before stop")
        PendingWarmupProtocol.started = started
        defer {
            PendingWarmupProtocol.started = nil
            session.invalidateAndCancel()
        }
        let coordinator = DictationCoordinator(
            store: store, geminiClient: makeMockClient(), providerSession: session,
            audioRecorder: recorder,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false)
        coordinator.settings.playSoundCues = false
        coordinator.settings.autoPasteEnabled = false
        var provider = try XCTUnwrap(coordinator.activeProvider)
        provider.warmupPath = "/warmup"
        try coordinator.saveProvider(provider, key: "")
        XCTAssertEqual(try store.loadProviders().providers.first?.warmupPath, "/warmup")
        coordinator.toggleManualRecording()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(recorder.startCount, 1)
        XCTAssertEqual(recorder.stopCount, 0)
        coordinator.toggleManualRecording()
        for _ in 0..<100 where coordinator.history.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(coordinator.history.count, 1)
        XCTAssertNil(coordinator.lastErrorMessage)
    }
}

extension EndToEndPipelineTests {
    func testStreamingCoordinator() async throws {
        guard let base = ProcessInfo.processInfo.environment["SADA_TEST_WS_BASE"] else {
            throw XCTSkip("Requires the local WebSocket test fixture")
        }
        XCTAssertEqual(base, "http://127.0.0.1:18771/v1")
        guard base == "http://127.0.0.1:18771/v1" else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = FakeAudioRecorder()
        recorder.nextAudio = makeSampleRecordedAudio()
        let coordinator = DictationCoordinator(
            store: LocalStore(baseDirectory: dir), audioRecorder: recorder,
            permissionProvider: { PermissionSnapshot(microphone: .authorized, accessibility: false) },
            startMonitoringImmediately: false)
        coordinator.settings.autoPasteEnabled = false
        coordinator.settings.playSoundCues = false
        let provider = ProviderConfig(
            name: "Fixture", baseURL: base, format: .realtime, models: ["gpt-live-transcribe"])
        try coordinator.saveProvider(provider, key: "")
        let original = NSPasteboard.general.changeCount
        for cancel in [true, false] {
            coordinator.toggleManualRecording()
            XCTAssertEqual(recorder.rate, 24000)
            recorder.sink?(Data(repeating: 42, count: 4800))
            for _ in 0..<100 where coordinator.liveTranscript.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
            XCTAssertEqual(coordinator.liveTranscript, "Draft")
            XCTAssertEqual(NSPasteboard.general.changeCount, original)
            XCTAssertTrue(coordinator.history.isEmpty)
            if cancel {
                coordinator.cancelCurrentRecording()
                XCTAssertTrue(coordinator.liveTranscript.isEmpty)
                continue
            }
            coordinator.toggleManualRecording()
            for _ in 0..<100 where coordinator.history.isEmpty { try await Task.sleep(for: .milliseconds(30)) }
            XCTAssertEqual(coordinator.history.map(\.text), ["Final text."])
            XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Final text.")
            XCTAssertTrue(coordinator.liveTranscript.isEmpty)
        }
    }
}
