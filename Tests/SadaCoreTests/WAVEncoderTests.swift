import XCTest

@testable import SadaCore

final class WAVEncoderTests: XCTestCase {
    func testEncodePCM16ToWAVWritesValidHeaderAndPayload() {
        // 1 second of 16 kHz mono 16-bit PCM = 32,000 bytes
        let sampleCount = 16_000
        var pcm = Data(capacity: sampleCount * 2)
        for i in 0..<sampleCount {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / 16_000.0
            let sample = Int16(sin(phase) * 16_000.0)
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { pcm.append(contentsOf: $0) }
        }

        let wav = WAVEncoder.encodePCM16ToWAV(pcmData: pcm, sampleRate: 16_000, channels: 1)

        XCTAssertEqual(wav.count, 44 + pcm.count)
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: wav.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: wav.subdata(in: 36..<40), encoding: .ascii), "data")

        let chunkSize = wav.subdata(in: 4..<8).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        let sampleRate = wav.subdata(in: 24..<28).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        let dataSize = wav.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }

        XCTAssertEqual(chunkSize, UInt32(36 + pcm.count))
        XCTAssertEqual(sampleRate, 16_000)
        XCTAssertEqual(dataSize, UInt32(pcm.count))
        XCTAssertEqual(wav.subdata(in: 44..<wav.count), pcm)
    }

    func testRMSAndDurationCalculations() {
        let silence = Data(repeating: 0, count: 3200)
        XCTAssertEqual(WAVEncoder.computeRMS(pcm16Data: silence), 0, accuracy: 0.0001)
        XCTAssertEqual(WAVEncoder.normalizedMeterLevel(rms: 0), 0)
        XCTAssertEqual(WAVEncoder.durationSeconds(pcmByteCount: 32_000), 1.0, accuracy: 0.0001)

        // Loud 440Hz tone at ~50% full scale -> RMS ~ 0.353
        var tone = Data(capacity: 3200)
        for i in 0..<1600 {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / 16_000.0
            let sample = Int16(sin(phase) * 16_384.0)
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { tone.append(contentsOf: $0) }
        }
        let rms = WAVEncoder.computeRMS(pcm16Data: tone)
        XCTAssertEqual(rms, 0.3535, accuracy: 0.01)
        XCTAssertGreaterThan(WAVEncoder.normalizedMeterLevel(rms: rms), 0.7)
    }
}
