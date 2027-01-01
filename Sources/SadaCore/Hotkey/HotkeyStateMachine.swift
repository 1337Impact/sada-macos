import Foundation

/// Pure modifier snapshot decoupled from AppKit/CoreGraphics for deterministic testing.
public struct ModifierSnapshot: Equatable, Sendable {
    public let control: Bool
    public let option: Bool
    public let command: Bool
    public let shift: Bool

    public init(control: Bool = false, option: Bool = false, command: Bool = false, shift: Bool = false) {
        self.control = control
        self.option = option
        self.command = command
        self.shift = shift
    }

    public var isTriggerComboPressed: Bool {
        control && option && !command && !shift
    }

    public var hasExtraDisqualifyingModifier: Bool {
        command || shift
    }

    public var anyTriggerKeyHeld: Bool {
        control || option
    }
}

public enum HotkeyAction: Equatable, Sendable {
    case none
    case startRecording
    case finishRecording
    case cancelRecording
}

/// Deterministic state machine for holding `Control + Option` to dictate.
///
/// Design choices:
/// - Starts immediately when both Control and Option are held (without Command or Shift) so the first syllable is never clipped.
/// - Cancels cleanly if Escape is pressed at any time, OR if another key/Command/Shift is pressed within `chordGraceWindow`
///   (so system shortcuts like `Control + Option + Left Arrow` for window snapping never trigger bogus transcriptions).
/// - Finishes as soon as either Control or Option is released, preventing sticky/delayed releases.
public struct HotkeyStateMachine: Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case recording(startedAt: TimeInterval)
        case cooldownUntilReleased
    }

    public static let escapeKeyCode: UInt16 = 53

    public private(set) var state: State = .idle
    public let chordGraceWindow: TimeInterval

    public init(chordGraceWindow: TimeInterval = 0.60) {
        self.chordGraceWindow = chordGraceWindow
    }

    public mutating func handleModifierChange(
        _ modifiers: ModifierSnapshot,
        timestamp: TimeInterval
    ) -> HotkeyAction {
        switch state {
        case .idle:
            if modifiers.isTriggerComboPressed {
                state = .recording(startedAt: timestamp)
                return .startRecording
            }
            return .none

        case .recording(let startedAt):
            // If Command or Shift gets added quickly after Control+Option (e.g. user pressing ⌃⌥⌘...),
            // treat it as a keyboard shortcut chord and cancel cleanly.
            if modifiers.hasExtraDisqualifyingModifier {
                let elapsed = timestamp - startedAt
                if elapsed <= chordGraceWindow {
                    state = .cooldownUntilReleased
                    return .cancelRecording
                }
            }

            // Releasing either Control or Option finishes recording immediately.
            if !modifiers.control || !modifiers.option {
                state = modifiers.anyTriggerKeyHeld ? .cooldownUntilReleased : .idle
                return .finishRecording
            }
            return .none

        case .cooldownUntilReleased:
            if !modifiers.anyTriggerKeyHeld {
                state = .idle
            }
            return .none
        }
    }

    public mutating func handleKeyDown(
        keyCode: UInt16,
        timestamp: TimeInterval
    ) -> HotkeyAction {
        guard case .recording(let startedAt) = state else {
            return .none
        }

        // Escape always cancels an active push-to-talk recording.
        if keyCode == Self.escapeKeyCode {
            state = .cooldownUntilReleased
            return .cancelRecording
        }

        // Any other key pressed shortly after holding Control+Option indicates a window/app shortcut (e.g., ⌃⌥←).
        let elapsed = timestamp - startedAt
        if elapsed <= chordGraceWindow {
            state = .cooldownUntilReleased
            return .cancelRecording
        }

        return .none
    }

    /// Reconciles state against live `CGEventSource` flags so a dropped macOS event can never leave recording stuck.
    public mutating func reconcileWithPolledModifiers(
        _ modifiers: ModifierSnapshot,
        timestamp: TimeInterval
    ) -> HotkeyAction {
        switch state {
        case .idle:
            return .none
        case .recording:
            if !modifiers.control || !modifiers.option {
                state = modifiers.anyTriggerKeyHeld ? .cooldownUntilReleased : .idle
                return .finishRecording
            }
            return .none
        case .cooldownUntilReleased:
            if !modifiers.anyTriggerKeyHeld {
                state = .idle
            }
            return .none
        }
    }

    public mutating func reset() {
        state = .idle
    }
}
