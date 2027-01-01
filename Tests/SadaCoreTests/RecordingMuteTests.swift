import AudioToolbox
import XCTest

@testable import SadaCore

final class RecordingMuteTests: XCTestCase {
    func testSettingsDefaultOffAndPersist() throws {
        var settings = AppSettings()
        let legacy = try JSONEncoder().encode(settings)
        settings = try JSONDecoder().decode(AppSettings.self, from: legacy)
        XCTAssertFalse(settings.muteBackgroundAudio)
        settings.muteBackgroundAudio = true
        let saved = try JSONEncoder().encode(settings)
        XCTAssertTrue(try JSONDecoder().decode(AppSettings.self, from: saved).muteBackgroundAudio)
    }

    @MainActor func testRouteChangeAndAlreadyMutedOutput() async {
        var device: UInt32 = 1
        var values: [UInt32: UInt32] = [1: 0, 2: 1]
        var writes = [UInt32]()
        let mute = RecordingMute(
            output: { device }, rate: { _ in 48000 },
            read: { values[$0.device] },
            write: {
                writes.append($0.device)
                values[$0.device] = $1
                return true
            })
        mute.begin()
        XCTAssertEqual(values[1], 1)
        device = 2
        mute.refresh()
        mute.end()
        XCTAssertEqual(values, [1: 0, 2: 1])
        XCTAssertEqual(writes, [1, 1])
    }

    @MainActor func testVolumeFallbackPreservesManualChanges() async {
        var volume = Float32(0.42).bitPattern
        let mute = RecordingMute(
            output: { 1 }, rate: { _ in 48000 },
            read: { $0.selector == kAudioDevicePropertyVolumeScalar ? volume : nil },
            write: { _, new in
                volume = new
                return true
            })
        mute.begin()
        XCTAssertEqual(volume, 0)
        mute.end()
        XCTAssertEqual(volume, Float32(0.42).bitPattern)
        mute.begin()
        volume = Float32(0.21).bitPattern
        mute.end()
        XCTAssertEqual(volume, Float32(0.21).bitPattern)
    }

    func testWatchdogIgnoresSilenceAndLimitsRetries() {
        var recovery = CaptureRecovery(now: 0)
        for i in 1...10 {
            recovery.receivedBuffer(now: Double(i))
            XCTAssertEqual(recovery.check(running: true, now: Double(i) + 0.5), .wait)
        }
        for time in [12, 14, 16, 18] {
            XCTAssertEqual(recovery.check(running: true, now: Double(time)), .restart)
        }
        XCTAssertEqual(recovery.check(running: false, now: 19), .fail)
        recovery.receivedBuffer(now: 20)
        XCTAssertEqual(recovery.check(running: false, now: 21), .restart)
    }
}
