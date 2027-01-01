import AVFoundation
import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: String  // Device UID
    public let deviceID: AudioDeviceID
    public let name: String

    public init(id: String, deviceID: AudioDeviceID, name: String) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
    }
}

public struct RecordedAudio: Sendable {
    public let wavData: Data
    public let durationSeconds: Double
    public let peakRMS: Float

    public init(wavData: Data, durationSeconds: Double, peakRMS: Float) {
        self.wavData = wavData
        self.durationSeconds = durationSeconds
        self.peakRMS = peakRMS
    }
}

public enum AudioRecorderError: LocalizedError {
    case alreadyRecording
    case invalidHardwareFormat
    case converterCreationFailed
    case engineStartFailed(String)
    case noAudioCaptured

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "Recording is already in progress."
        case .invalidHardwareFormat:
            return "Could not access microphone audio format. Check your input device in System Settings."
        case .converterCreationFailed:
            return "Failed to configure 16 kHz audio converter."
        case .engineStartFailed(let message):
            return "Microphone could not be started: \(message)"
        case .noAudioCaptured:
            return "No audio was captured."
        }
    }
}

/// Injectable protocol so end-to-end tests can feed real WAV speech clips into `DictationCoordinator`.
public protocol AudioRecording: AnyObject, Sendable {
    var onAudioLevel: (@Sendable (Float) -> Void)? { get set }
    var onCaptureFailure: (@Sendable () -> Void)? { get set }
    var onMaxDurationReached: (@Sendable () -> Void)? { get set }
    func startStreaming(preferredDeviceUID: String?, sampleRate: Int, onPCM: @escaping @Sendable (Data) -> Void) throws
    func start(preferredDeviceUID: String?) throws
    func stop() -> RecordedAudio?
    func cancel()
}

/// Captures microphone audio into 16 kHz mono 16-bit PCM WAV.
///
/// Default batch recordings use AVAudioRecorder. Streaming and explicit devices use
/// Audio Queue Services to select the input before starting and convert directly to PCM.
public final class AudioRecorder: AudioRecording, @unchecked Sendable {
    public static let maxDurationSeconds: Double = 300.0  // 5 min (~9.6 MB WAV, safely < 20 MB Gemini inline limit)

    private let queue = DispatchQueue(label: "com.sada.audiorecorder", qos: .userInteractive)
    private var isRecording = false
    private var maxDurationTimer: DispatchSourceTimer?

    // Primary path: AVAudioRecorder (AudioQueueServices)
    private var avRecorder: AVAudioRecorder?
    private var tempFileURL: URL?
    private var meterTimer: DispatchSourceTimer?

    private var input: PCMInput?
    private var pcmBuffer = Data()
    private var streamSink: (@Sendable (Data) -> Void)?
    private var streamRate = 16000
    private var peakRMS: Float = 0
    private var inputMonitor: DispatchSourceTimer?
    private var inputGeneration = 0
    private var recovery = CaptureRecovery()

    public var onAudioLevel: (@Sendable (Float) -> Void)?
    public var onCaptureFailure: (@Sendable () -> Void)?
    public var onMaxDurationReached: (@Sendable () -> Void)?

    public init() {}

    /// Enumerates all macOS audio input devices via CoreAudio.
    public static func availableInputDevices() -> [AudioInputDevice] {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &propertyAddress,
                0,
                nil,
                &dataSize
            ) == noErr
        else {
            return []
        }

        let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &propertyAddress,
                0,
                nil,
                &dataSize,
                &deviceIDs
            ) == noErr
        else {
            return []
        }

        var result: [AudioInputDevice] = []
        for deviceID in deviceIDs {
            guard hasInputChannels(deviceID: deviceID),
                let uid = stringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID),
                let name = stringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
            else {
                continue
            }
            result.append(AudioInputDevice(id: uid, deviceID: deviceID, name: name))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Starts capturing microphone audio. Safe to call from any thread.
    public func startStreaming(
        preferredDeviceUID: String?, sampleRate: Int,
        onPCM: @escaping @Sendable (Data) -> Void
    ) throws {
        try queue.sync {
            guard !isRecording else { throw AudioRecorderError.alreadyRecording }
            try startInputLocked(preferredDeviceUID: preferredDeviceUID, sampleRate: sampleRate)
            streamSink = onPCM
            streamRate = sampleRate
            isRecording = true
            startMaxDurationTimer()
        }
    }

    public func start(preferredDeviceUID: String? = nil) throws {
        try queue.sync {
            if isRecording {
                throw AudioRecorderError.alreadyRecording
            }

            if let uid = preferredDeviceUID, !uid.isEmpty {
                try startInputLocked(preferredDeviceUID: uid)
            } else {
                try startWithAVAudioRecorderLocked()
            }

            self.isRecording = true
            self.startMaxDurationTimer()
        }
    }

    /// Returns the recording as WAV at the rate it was captured (16 kHz, or the stream's rate).
    public func stop() -> RecordedAudio? {
        queue.sync {
            guard isRecording else { return nil }

            if let recorder = avRecorder {
                let url = tempFileURL
                teardownAVAudioRecorderLocked(recorder: recorder)
                isRecording = false
                maxDurationTimer?.cancel()
                maxDurationTimer = nil

                guard let url else { return nil }
                defer { try? FileManager.default.removeItem(at: url) }
                guard let wavData = try? Data(contentsOf: url), wavData.count > 44 else {
                    return nil
                }

                // Extract raw PCM payload after WAV header (find "data" chunk cleanly)
                let pcmSlice = Self.extractPCMData(fromWAV: wavData)
                guard !pcmSlice.isEmpty else { return nil }
                let duration = WAVEncoder.durationSeconds(pcmByteCount: pcmSlice.count)
                let peak = Self.computePeakWindowRMS(pcm16Data: pcmSlice)
                // Re-wrap in canonical 44-byte RIFF WAV header so Gemini always receives standard WAV
                let canonicalWAV = WAVEncoder.encodePCM16ToWAV(pcmData: pcmSlice)
                return RecordedAudio(wavData: canonicalWAV, durationSeconds: duration, peakRMS: peak)
            }

            // Streaming or explicit input device
            teardownInputLocked()
            let rate = streamSink != nil ? streamRate : WAVEncoder.defaultSampleRate
            streamSink = nil
            let capturedPCM = pcmBuffer
            let peak = peakRMS
            pcmBuffer.removeAll(keepingCapacity: false)
            peakRMS = 0

            guard !capturedPCM.isEmpty else { return nil }
            let duration = Double(capturedPCM.count) / Double(rate * 2)
            let wav = WAVEncoder.encodePCM16ToWAV(pcmData: capturedPCM, sampleRate: rate)
            return RecordedAudio(wavData: wav, durationSeconds: duration, peakRMS: peak)
        }
    }

    /// Cancels recording immediately and discards buffered audio.
    public func cancel() {
        queue.sync {
            guard isRecording else { return }
            if let recorder = avRecorder {
                let url = tempFileURL
                teardownAVAudioRecorderLocked(recorder: recorder)
                if let url { try? FileManager.default.removeItem(at: url) }
            }
            teardownInputLocked()
            streamSink = nil
            pcmBuffer.removeAll(keepingCapacity: false)
            peakRMS = 0
        }
    }

    // MARK: - Primary Path: AVAudioRecorder (AudioQueueServices)

    private func startWithAVAudioRecorderLocked() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-rec-\(UUID().uuidString).wav")

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: Double(WAVEncoder.defaultSampleRate),
            AVNumberOfChannelsKey: WAVEncoder.defaultChannels,
            AVLinearPCMBitDepthKey: WAVEncoder.bitsPerSample,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let recorder: AVAudioRecorder
        do {
            recorder = try AVAudioRecorder(url: url, settings: settings)
        } catch {
            throw AudioRecorderError.engineStartFailed(error.localizedDescription)
        }

        recorder.isMeteringEnabled = true
        guard recorder.prepareToRecord(), recorder.record() else {
            try? FileManager.default.removeItem(at: url)
            throw AudioRecorderError.engineStartFailed("Could not start audio recorder.")
        }

        self.avRecorder = recorder
        self.tempFileURL = url

        // Poll live metering at 30 Hz for smooth HUD waveform animation
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(33), repeating: .milliseconds(33))
        timer.setEventHandler { [weak self] in
            guard let self, self.isRecording, let rec = self.avRecorder else { return }
            rec.updateMeters()
            let avgPowerDb = rec.averagePower(forChannel: 0)  // -160 dB to 0 dB
            let minDb: Float = -54.0
            let maxDb: Float = -10.0
            let clamped = min(max(avgPowerDb, minDb), maxDb)
            let linear = (clamped - minDb) / (maxDb - minDb)
            let level = pow(linear, 0.72)
            self.onAudioLevel?(level)
        }
        timer.resume()
        self.meterTimer = timer
    }

    private func teardownAVAudioRecorderLocked(recorder: AVAudioRecorder) {
        meterTimer?.cancel()
        meterTimer = nil
        recorder.stop()
        avRecorder = nil
        tempFileURL = nil
    }

    /// Scans a RIFF/WAVE file for the `"data"` sub-chunk (AVAudioRecorder may insert a `FLLR` padding chunk).
    public static func extractPCMData(fromWAV wav: Data) -> Data {
        guard wav.count >= 44 else { return Data() }
        var offset = 12  // Skip "RIFF" + size + "WAVE"
        while offset + 8 <= wav.count {
            let chunkID = String(data: wav.subdata(in: offset..<(offset + 4)), encoding: .ascii)
            let chunkSize = Int(
                wav.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                    $0.load(as: UInt32.self).littleEndian
                })
            let dataStart = offset + 8
            if chunkID == "data" {
                let dataEnd = min(wav.count, dataStart + max(0, chunkSize))
                return wav.subdata(in: dataStart..<dataEnd)
            }
            // RIFF chunks are word-aligned (padded to even byte boundary)
            let advance = 8 + chunkSize + (chunkSize % 2)
            if advance <= 0 { break }
            offset += advance
        }
        return wav.subdata(in: 44..<wav.count)
    }

    /// Computes peak 100ms-window RMS across PCM16 audio so brief speech inside a longer recording isn't diluted.
    public static func computePeakWindowRMS(pcm16Data: Data) -> Float {
        let windowBytes = WAVEncoder.defaultSampleRate * 2 / 10  // 100ms = 3200 bytes
        guard pcm16Data.count > windowBytes else {
            return WAVEncoder.computeRMS(pcm16Data: pcm16Data)
        }
        var maxRMS: Float = 0
        var offset = 0
        while offset < pcm16Data.count {
            let end = min(pcm16Data.count, offset + windowBytes)
            let rms = WAVEncoder.computeRMS(pcm16Data: pcm16Data.subdata(in: offset..<end))
            if rms > maxRMS { maxRMS = rms }
            offset += windowBytes
        }
        return maxRMS
    }

    // MARK: - Streaming and custom devices

    private func startInputLocked(preferredDeviceUID: String?, sampleRate: Int = WAVEncoder.defaultSampleRate) throws {
        pcmBuffer.removeAll(keepingCapacity: true)
        peakRMS = 0
        try openInput(uid: preferredDeviceUID, rate: sampleRate)
        recovery = CaptureRecovery()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.isRecording else { return }
            switch self.recovery.check(running: self.input != nil) {
            case .wait: return
            case .fail:
                self.inputMonitor?.cancel()
                self.onCaptureFailure?()
            case .restart:
                // Retain the socket, audio already captured and original recording deadline.
                self.input = nil
                try? self.openInput(uid: preferredDeviceUID, rate: sampleRate)
            }
        }
        inputMonitor = timer
        timer.resume()
    }

    private func openInput(uid: String?, rate: Int) throws {
        inputGeneration &+= 1
        let generation = inputGeneration
        input = try PCMInput(uid: uid, rate: rate) { [weak self] chunk in
            self?.accept(chunk, generation: generation)
        }
    }

    private func teardownInputLocked() {
        inputMonitor?.cancel()
        inputMonitor = nil
        inputGeneration &+= 1
        maxDurationTimer?.cancel()
        maxDurationTimer = nil
        input = nil
        isRecording = false
    }

    private func startMaxDurationTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.maxDurationSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, self.isRecording else { return }
            self.onMaxDurationReached?()
        }
        timer.resume()
        maxDurationTimer = timer
    }

    private func accept(_ chunk: Data, generation: Int) {
        let rms = WAVEncoder.computeRMS(pcm16Data: chunk)
        let level = WAVEncoder.normalizedMeterLevel(rms: rms)

        queue.async { [weak self] in
            guard let self, self.isRecording, self.inputGeneration == generation else { return }
            self.recovery.receivedBuffer()
            if let sink = self.streamSink {
                sink(chunk)
            }
            // Streams keep a copy too, so a failed live session can be retried.
            self.pcmBuffer.append(chunk)
            if rms > self.peakRMS {
                self.peakRMS = rms
            }
            self.onAudioLevel?(level)
        }
    }

    // MARK: - CoreAudio Helpers

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
            dataSize > 0
        else {
            return false
        }

        let bufferListPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListPointer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, bufferListPointer) == noErr else {
            return false
        }

        let audioBufferList = UnsafeMutableAudioBufferListPointer(
            bufferListPointer.assumingMemoryBound(to: AudioBufferList.self)
        )
        let totalChannels = audioBufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
        return totalChannels > 0
    }

    private static func stringProperty(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value) == noErr,
            let cfString = value?.takeRetainedValue()
        else {
            return nil
        }
        return cfString as String
    }
}

// Track buffer delivery, not amplitude. A silent microphone is still delivering data.
struct CaptureRecovery {
    enum Action { case wait, restart, fail }
    private var lastProgress: TimeInterval
    private var attempts = 0

    init(now: TimeInterval = ProcessInfo.processInfo.systemUptime) { lastProgress = now }

    mutating func receivedBuffer(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastProgress = now
        attempts = 0
    }

    mutating func check(running: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Action {
        let delay = running ? 1.6 : (attempts == 0 ? 0.2 : 0.8)
        guard now - lastProgress >= delay else { return .wait }
        guard attempts < 4 else { return .fail }
        attempts += 1
        lastProgress = now
        return .restart
    }
}

// The callback context stays alive until synchronous disposal has drained callbacks.
private final class PCMInput {
    private final class Sink {
        let receive: (Data) -> Void
        init(_ receive: @escaping (Data) -> Void) { self.receive = receive }
    }

    private let sink: Sink
    private var audioQueue: AudioQueueRef?

    init(uid: String?, rate: Int, receive: @escaping (Data) -> Void) throws {
        sink = Sink(receive)
        guard (8000...192000).contains(rate) else { throw AudioRecorderError.invalidHardwareFormat }
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        func check(_ status: OSStatus) throws {
            if status != noErr {
                throw AudioRecorderError.engineStartFailed(
                    "Core Audio (\(status)). Check Microphone Input in Settings.")
            }
        }
        try check(
            AudioQueueNewInput(
                &format,
                { context, queue, buffer, _, _, _ in
                    guard let context else { return }
                    let count = Int(buffer.pointee.mAudioDataByteSize)
                    guard count > 0 else { return }
                    let data = Data(bytes: buffer.pointee.mAudioData, count: count)
                    AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
                    Unmanaged<Sink>.fromOpaque(context).takeUnretainedValue().receive(data)
                }, Unmanaged.passUnretained(sink).toOpaque(), nil, nil, 0, &audioQueue))
        guard let queue = audioQueue else { throw AudioRecorderError.invalidHardwareFormat }
        if let uid, !uid.isEmpty {
            var device = uid as CFString
            try check(
                withUnsafePointer(to: &device) {
                    AudioQueueSetProperty(
                        queue, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString>.size))
                })
        }
        for _ in 0..<4 {
            var buffer: AudioQueueBufferRef?
            // 50 ms of mono 16-bit PCM per buffer.
            try check(AudioQueueAllocateBuffer(queue, UInt32(rate / 20 * 2), &buffer))
            guard let buffer else { throw AudioRecorderError.invalidHardwareFormat }
            try check(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
        }
        try check(AudioQueueStart(queue, nil))
    }

    deinit {
        if let audioQueue { AudioQueueDispose(audioQueue, true) }
    }
}
