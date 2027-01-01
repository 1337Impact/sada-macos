import AudioToolbox
import CoreAudio
import Foundation

@MainActor
public protocol RecordingOutputMuting: AnyObject {
    func begin()
    func end()
}

/// Changes only the output scope. An input device can share the same Core Audio ID.
@MainActor
final class RecordingMute: RecordingOutputMuting {
    struct Control: Hashable {
        let device: AudioDeviceID
        let rate: Float64
        let selector: AudioObjectPropertySelector
        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain)
        }
        // Mute uses UInt32. Scalar volume uses the same four bytes as Float32.
        var silentValue: UInt32 { selector == kAudioDevicePropertyMute ? 1 : Float32(0).bitPattern }
    }

    private let output: () -> AudioDeviceID?
    private let rate: (AudioDeviceID) -> Float64
    private let read: (Control) -> UInt32?
    private let write: (Control, UInt32) -> Bool
    private var changed: [Control: UInt32] = [:]
    private var availableSince: [Control: TimeInterval] = [:]
    private var current: Control?
    private var recheckAt: TimeInterval?
    private var timer: Timer?
    private var retry: Task<Void, Never>?

    init(
        output: @escaping () -> AudioDeviceID? = {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var device = AudioDeviceID(0)
            var size = UInt32(MemoryLayout.size(ofValue: device))
            guard
                AudioObjectGetPropertyData(
                    AudioObjectID(kAudioObjectSystemObject), &address,
                    0, nil, &size, &device) == noErr, device != 0
            else { return nil }
            return device
        },
        rate: @escaping (AudioDeviceID) -> Float64 = { device in
            // A headset can retain its device ID while swapping independent mute controls.
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyNominalSampleRate,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Float64 = 0
            var size = UInt32(MemoryLayout.size(ofValue: value))
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
            return value
        },
        read: @escaping (Control) -> UInt32? = { control in
            var address = control.address
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout.size(ofValue: value))
            guard AudioObjectGetPropertyData(control.device, &address, 0, nil, &size, &value) == noErr else {
                return nil
            }
            return value
        },
        write: @escaping (Control, UInt32) -> Bool = { control, value in
            var address = control.address
            var settable: DarwinBoolean = false
            var data = value
            guard AudioObjectIsPropertySettable(control.device, &address, &settable) == noErr,
                settable.boolValue
            else { return false }
            return AudioObjectSetPropertyData(control.device, &address, 0, nil, 4, &data) == noErr
        }
    ) {
        self.output = output
        self.rate = rate
        self.read = read
        self.write = write
    }

    func begin() {
        guard timer == nil else { return }
        retry?.cancel()
        refresh()
        // Bluetooth can replace the default output as its microphone activates.
        let monitor = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.timer != nil else { return }
                self.refresh()
            }
        }
        timer = monitor
        RunLoop.main.add(monitor, forMode: .common)
    }

    func refresh() {
        guard let device = output() else { return }
        let frequency = rate(device)
        if current?.device == device && current?.rate == frequency {
            // Core Audio may report the old profile's mute value during negotiation.
            guard let deadline = recheckAt, ProcessInfo.processInfo.systemUptime >= deadline else { return }
            recheckAt = nil
        } else if current != nil {
            recheckAt = ProcessInfo.processInfo.systemUptime + 0.6
        }
        restore(except: device)
        for selector in [
            kAudioDevicePropertyMute, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            kAudioDevicePropertyVolumeScalar,
        ] {
            let control = Control(device: device, rate: frequency, selector: selector)
            guard let original = read(control) else { continue }
            if original != control.silentValue {
                guard write(control, control.silentValue) else { continue }
                changed[control] = original
            }
            current = control
            return
        }
    }

    private func restore(except active: AudioDeviceID? = nil) {
        for (control, value) in changed where control.device != active {
            guard rate(control.device) == control.rate else {
                availableSince[control] = .infinity
                continue
            }
            // A returning Bluetooth profile publishes its rate before its actual mute state.
            if let since = availableSince[control] {
                let now = ProcessInfo.processInfo.systemUptime
                if since.isInfinite { availableSince[control] = now }
                guard now - since >= 0.8 else { continue }
                availableSince[control] = nil
            }
            guard let now = read(control) else { continue }
            // A manual volume change during recording takes precedence.
            if now != control.silentValue || write(control, value) {
                changed.removeValue(forKey: control)
            }
        }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        current = nil
        recheckAt = nil
        retry?.cancel()
        restore()
        guard !changed.isEmpty else { return }
        retry = Task { [weak self] in
            for _ in 0..<100 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, !self.changed.isEmpty else { return }
                self.restore()
            }
            self?.changed.removeAll()
            self?.availableSince.removeAll()
        }
    }
}
