import AVFoundation
import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation

public enum MicrophonePermissionStatus: String, Sendable, Equatable {
    case authorized
    case notDetermined
    case denied
    case restricted

    public var isGranted: Bool { self == .authorized }
}

public struct PermissionSnapshot: Equatable, Sendable {
    public let microphone: MicrophonePermissionStatus
    public let accessibility: Bool

    public init(microphone: MicrophonePermissionStatus, accessibility: Bool) {
        self.microphone = microphone
        self.accessibility = accessibility
    }

    public var allGranted: Bool {
        microphone.isGranted && accessibility
    }
}

/// Checks and requests macOS Microphone & Accessibility permissions cleanly.
public enum PermissionsManager {
    public static func currentSnapshot() -> PermissionSnapshot {
        PermissionSnapshot(
            microphone: microphoneStatus(),
            accessibility: isAccessibilityGranted()
        )
    }

    public static func microphoneStatus() -> MicrophonePermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    public static func requestMicrophoneAccess() async -> Bool {
        let current = microphoneStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted {
            await MainActor.run {
                openMicrophoneSettings()
            }
            return false
        }
        return await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    public static func isAccessibilityGranted() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanFalse!] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            return true
        }
        return CGPreflightPostEventAccess()
    }

    @MainActor
    public static func promptForAccessibility() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue!] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        _ = CGRequestPostEventAccess()
    }

    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}
