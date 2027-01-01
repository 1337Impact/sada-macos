import Foundation

/// Encodes 16-bit signed linear PCM samples into a standard RIFF/WAVE payload (`audio/wav`)
/// and computes lightweight RMS metrics for silence detection and waveform visualization.
public enum WAVEncoder {
    public static let defaultSampleRate: Int = 16_000
    public static let defaultChannels: Int = 1
    public static let bitsPerSample: Int = 16

    /// Wraps raw 16-bit little-endian PCM bytes in a 44-byte RIFF WAV header.
    public static func encodePCM16ToWAV(
        pcmData: Data,
        sampleRate: Int = defaultSampleRate,
        channels: Int = defaultChannels
    ) -> Data {
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        let blockAlign = UInt16(channels * (bitsPerSample / 8))
        let dataSize = UInt32(clamping: pcmData.count)
        let chunkSize = UInt32(clamping: 36 + pcmData.count)

        var wav = Data(capacity: 44 + pcmData.count)

        // RIFF chunk descriptor
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46])  // "RIFF"
        wav.appendLittleEndian(chunkSize)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45])  // "WAVE"

        // fmt sub-chunk
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])  // "fmt "
        wav.appendLittleEndian(UInt32(16))  // Subchunk1Size (16 for PCM)
        wav.appendLittleEndian(UInt16(1))  // AudioFormat (1 = PCM)
        wav.appendLittleEndian(UInt16(channels))  // NumChannels
        wav.appendLittleEndian(UInt32(sampleRate))  // SampleRate
        wav.appendLittleEndian(UInt32(byteRate))  // ByteRate
        wav.appendLittleEndian(blockAlign)  // BlockAlign
        wav.appendLittleEndian(UInt16(bitsPerSample))  // BitsPerSample

        // data sub-chunk
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61])  // "data"
        wav.appendLittleEndian(dataSize)
        wav.append(pcmData)

        return wav
    }

    /// Computes normalized RMS energy in `[0.0, 1.0]` for signed 16-bit little-endian PCM data.
    public static func computeRMS(pcm16Data: Data) -> Float {
        let sampleCount = pcm16Data.count / 2
        guard sampleCount > 0 else { return 0 }

        var sumSquares: Double = 0
        pcm16Data.withUnsafeBytes { rawBuffer in
            let samples = rawBuffer.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let normalized = Double(Int16(littleEndian: samples[i])) / 32768.0
                sumSquares += normalized * normalized
            }
        }
        let rms = sqrt(sumSquares / Double(sampleCount))
        return Float(min(1.0, max(0.0, rms)))
    }

    /// Maps linear RMS `[0, 1]` onto a visually responsive `[0, 1]` meter curve.
    public static func normalizedMeterLevel(rms: Float) -> Float {
        guard rms > 0.0001 else { return 0 }
        let db = 20.0 * log10(rms)
        // Speech typically spans -54 dB (soft voice) to -10 dB (loud close voice)
        let minDb: Float = -54.0
        let maxDb: Float = -10.0
        let clamped = min(max(db, minDb), maxDb)
        let linear = (clamped - minDb) / (maxDb - minDb)
        return pow(linear, 0.72)
    }

    /// Computes audio duration in seconds from PCM16 byte count.
    public static func durationSeconds(
        pcmByteCount: Int,
        sampleRate: Int = defaultSampleRate,
        channels: Int = defaultChannels
    ) -> Double {
        let bytesPerSecond = Double(sampleRate * channels * (bitsPerSample / 8))
        guard bytesPerSecond > 0 else { return 0 }
        return Double(pcmByteCount) / bytesPerSecond
    }

    /// The sample rate in a canonical 44-byte WAV header, or nil if the data isn't one.
    public static func sampleRate(ofWAV wav: Data) -> Int? {
        guard wav.count >= 44, wav.prefix(4) == Data("RIFF".utf8) else { return nil }
        let bytes = [UInt8](wav[wav.startIndex + 24..<wav.startIndex + 28])
        let rate = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        return rate > 0 ? rate : nil
    }

    /// Converts mono 16-bit PCM between sample rates with linear interpolation.
    public static func resamplePCM16(_ pcm: Data, from source: Int, to target: Int) -> Data {
        guard source != target, source > 0, target > 0 else { return pcm }
        let bytes = [UInt8](pcm)
        let input = stride(from: 0, to: bytes.count - 1, by: 2).map {
            Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
        }
        guard input.count > 1 else { return pcm }
        let count = Int(Double(input.count) * Double(target) / Double(source))
        let step = Double(source) / Double(target)
        var output = Data(capacity: count * 2)
        for i in 0..<count {
            let position = Double(i) * step
            let index = min(Int(position), input.count - 1)
            let next = min(index + 1, input.count - 1)
            let fraction = position - Double(index)
            output.appendLittleEndian(Int16(Double(input[index]) * (1 - fraction) + Double(input[next]) * fraction))
        }
        return output
    }
}

extension Data {
    fileprivate mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { bytes in
            append(contentsOf: bytes)
        }
    }
}
