import XCTest

@testable import SadaCore

final class HotkeyStateMachineTests: XCTestCase {
    func testHoldControlThenOptionStartsAndReleaseFinishes() {
        var sm = HotkeyStateMachine()

        // Press Control alone -> idle
        XCTAssertEqual(sm.handleModifierChange(ModifierSnapshot(control: true), timestamp: 1.0), .none)
        XCTAssertEqual(sm.state, .idle)

        // Add Option -> starts recording
        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 1.02),
            .startRecording
        )
        XCTAssertEqual(sm.state, .recording(startedAt: 1.02))

        // Release Option while Control is still down -> finishes immediately & enters cooldown
        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: false), timestamp: 3.5),
            .finishRecording
        )
        XCTAssertEqual(sm.state, .cooldownUntilReleased)

        // Pressing Option again without releasing Control stays in cooldown
        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 3.6),
            .none
        )

        // Release both -> returns to idle
        XCTAssertEqual(sm.handleModifierChange(ModifierSnapshot(), timestamp: 3.7), .none)
        XCTAssertEqual(sm.state, .idle)
    }

    func testCommandOrShiftAddedWithinGraceWindowCancelsAsShortcutChord() {
        var sm = HotkeyStateMachine(chordGraceWindow: 0.6)

        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 10.0),
            .startRecording
        )
        // User hits Command 80ms later for a ⌃⌥⌘ shortcut
        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true, command: true), timestamp: 10.08),
            .cancelRecording
        )
        XCTAssertEqual(sm.state, .cooldownUntilReleased)
    }

    func testWindowTilingKeyChordCancelsWithinGraceWindow() {
        var sm = HotkeyStateMachine(chordGraceWindow: 0.6)

        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 5.0),
            .startRecording
        )
        // User presses Left Arrow (keyCode 123) 150ms later
        XCTAssertEqual(sm.handleKeyDown(keyCode: 123, timestamp: 5.15), .cancelRecording)
        XCTAssertEqual(sm.state, .cooldownUntilReleased)
    }

    func testEscapeCancelsAtAnyDuration() {
        var sm = HotkeyStateMachine(chordGraceWindow: 0.6)

        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 1.0),
            .startRecording
        )
        // Non-escape key after grace window does NOT cancel
        XCTAssertEqual(sm.handleKeyDown(keyCode: 49, timestamp: 4.0), .none)
        XCTAssertEqual(sm.state, .recording(startedAt: 1.0))

        // Escape after 12 seconds DOES cancel
        XCTAssertEqual(sm.handleKeyDown(keyCode: HotkeyStateMachine.escapeKeyCode, timestamp: 13.0), .cancelRecording)
        XCTAssertEqual(sm.state, .cooldownUntilReleased)
    }

    func testWatchdogPollRecoversFromMissedReleaseEvent() {
        var sm = HotkeyStateMachine()

        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true), timestamp: 2.0),
            .startRecording
        )

        // While still held -> no action
        XCTAssertEqual(
            sm.reconcileWithPolledModifiers(ModifierSnapshot(control: true, option: true), timestamp: 2.5),
            .none
        )

        // Missed flagsChanged release detected by CGEventSource poll -> finishes cleanly
        XCTAssertEqual(
            sm.reconcileWithPolledModifiers(ModifierSnapshot(), timestamp: 2.7),
            .finishRecording
        )
        XCTAssertEqual(sm.state, .idle)
    }

    func testDoesNotTriggerWhenCommandAlreadyHeld() {
        var sm = HotkeyStateMachine()
        XCTAssertEqual(
            sm.handleModifierChange(ModifierSnapshot(control: true, option: true, command: true), timestamp: 1.0),
            .none
        )
        XCTAssertEqual(sm.state, .idle)
    }
}
