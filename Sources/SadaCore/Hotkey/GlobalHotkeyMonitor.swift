import AppKit
import CoreGraphics
import Foundation

/// Monitors global and local `Control + Option` hold/release events on macOS.
///
/// Combines:
/// 1. Global + Local `NSEvent` monitors for zero-latency press/release detection across all apps.
/// 2. An on-demand watchdog timer (active ONLY while recording or cooling down — 0% CPU at idle)
///    checking `CGEventSource.flagsState(.combinedSessionState)` so dropped events can never leave recording stuck.
@MainActor
public final class GlobalHotkeyMonitor {
    private var stateMachine = HotkeyStateMachine()
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var watchdogTimer: Timer?
    private var isStarted = false

    public var onStartRecording: (() -> Void)?
    public var onFinishRecording: (() -> Void)?
    public var onCancelRecording: (() -> Void)?

    public init() {}

    deinit {
        // Ensure timers/monitors don't linger if deallocated
        watchdogTimer?.invalidate()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.processFlags(event.modifierFlags)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.processFlags(event.modifierFlags)
            return event
        }

        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.processKeyDown(keyCode: event.keyCode)
            }
        }

        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.processKeyDown(keyCode: event.keyCode)
            return event
        }
    }

    public func stop() {
        guard isStarted else { return }
        isStarted = false
        stopWatchdog()

        if let m = globalFlagsMonitor {
            NSEvent.removeMonitor(m)
            globalFlagsMonitor = nil
        }
        if let m = localFlagsMonitor {
            NSEvent.removeMonitor(m)
            localFlagsMonitor = nil
        }
        if let m = globalKeyDownMonitor {
            NSEvent.removeMonitor(m)
            globalKeyDownMonitor = nil
        }
        if let m = localKeyDownMonitor {
            NSEvent.removeMonitor(m)
            localKeyDownMonitor = nil
        }

        stateMachine.reset()
    }

    /// Resets the state machine if recording was ended externally (e.g. max duration or manual stop).
    public func forceReset() {
        stateMachine.reset()
        stopWatchdog()
    }

    // MARK: - Event Processing

    private func processFlags(_ flags: NSEvent.ModifierFlags) {
        let snapshot = Self.snapshot(from: flags)
        let action = stateMachine.handleModifierChange(snapshot, timestamp: ProcessInfo.processInfo.systemUptime)
        dispatch(action)
        updateWatchdogState()
    }

    private func processKeyDown(keyCode: UInt16) {
        let action = stateMachine.handleKeyDown(keyCode: keyCode, timestamp: ProcessInfo.processInfo.systemUptime)
        dispatch(action)
        updateWatchdogState()
    }

    private func dispatch(_ action: HotkeyAction) {
        switch action {
        case .none:
            break
        case .startRecording:
            onStartRecording?()
        case .finishRecording:
            onFinishRecording?()
        case .cancelRecording:
            onCancelRecording?()
        }
    }

    private func updateWatchdogState() {
        switch stateMachine.state {
        case .idle:
            stopWatchdog()
        case .recording, .cooldownUntilReleased:
            startWatchdogIfNeeded()
        }
    }

    private func startWatchdogIfNeeded() {
        guard watchdogTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollModifiers()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    private func stopWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
    }

    private func pollModifiers() {
        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        let snapshot = ModifierSnapshot(
            control: cgFlags.contains(.maskControl),
            option: cgFlags.contains(.maskAlternate),
            command: cgFlags.contains(.maskCommand),
            shift: cgFlags.contains(.maskShift)
        )
        let action = stateMachine.reconcileWithPolledModifiers(
            snapshot,
            timestamp: ProcessInfo.processInfo.systemUptime
        )
        dispatch(action)
        updateWatchdogState()
    }

    private static func snapshot(from flags: NSEvent.ModifierFlags) -> ModifierSnapshot {
        let relevant = flags.intersection(.deviceIndependentFlagsMask)
        return ModifierSnapshot(
            control: relevant.contains(.control),
            option: relevant.contains(.option),
            command: relevant.contains(.command),
            shift: relevant.contains(.shift)
        )
    }
}
