import AppKit
import CoreGraphics
import Foundation

public struct InjectionOutcome: Equatable, Sendable {
    public let copiedToClipboard: Bool
    public let pastedAutomatically: Bool

    public init(copiedToClipboard: Bool, pastedAutomatically: Bool) {
        self.copiedToClipboard = copiedToClipboard
        self.pastedAutomatically = pastedAutomatically
    }
}

/// Inserts transcribed text into the active macOS application via temporary pasteboard + `⌘V`,
/// preserving the user's previous clipboard contents afterward.
@MainActor
public final class TextInjector {
    private struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    /// Maximum total bytes of previous clipboard contents to snapshot/restore (avoid stalling on huge Finder copies).
    private static let maxRestoreBytes = 5 * 1024 * 1024

    public init() {}

    /// Inserts `text` into the currently active app (if allowed and accessible), otherwise copies it to clipboard.
    public func inject(
        text: String,
        autoPaste: Bool,
        restoreClipboard: Bool,
        skipPasteIfSelfFocused: Bool = true
    ) async -> InjectionOutcome {
        let pasteboard = NSPasteboard.general

        let isSelfFrontmost =
            NSWorkspace.shared.frontmostApplication?.processIdentifier
            == ProcessInfo.processInfo.processIdentifier
        let hasAccessibility = PermissionsManager.isAccessibilityGranted()

        // If Sada itself is frontmost without an active text field, copy cleanly without beeping.
        let selfHasEditableFocus: Bool = {
            guard isSelfFrontmost, let responder = NSApp.keyWindow?.firstResponder else { return false }
            return responder is NSTextView || responder is NSText
        }()

        let shouldSimulatePaste =
            autoPaste
            && hasAccessibility
            && (!skipPasteIfSelfFocused || !isSelfFrontmost || selfHasEditableFocus)

        guard shouldSimulatePaste else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return InjectionOutcome(copiedToClipboard: true, pastedAutomatically: false)
        }

        let previousSnapshot = restoreClipboard ? captureClipboard(pasteboard) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let writtenChangeCount = pasteboard.changeCount

        // Allow pasteboard change to propagate before simulating ⌘V.
        try? await Task.sleep(nanoseconds: 35_000_000)
        simulateCommandV()

        if let previousSnapshot, restoreClipboard {
            // Give Chromium/Electron/AppKit apps plenty of time to consume ⌘V before restoring.
            try? await Task.sleep(nanoseconds: 320_000_000)
            if pasteboard.changeCount == writtenChangeCount {
                restoreClipboardContents(previousSnapshot, to: pasteboard)
            }
        }

        return InjectionOutcome(copiedToClipboard: true, pastedAutomatically: true)
    }

    public func copyOnly(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Private Helpers

    private func simulateCommandV() {
        let vKeyCode: CGKeyCode = 9  // kVK_ANSI_V
        guard let source = CGEventSource(stateID: .hidSystemState),
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }

    private func captureClipboard(_ pasteboard: NSPasteboard) -> ClipboardSnapshot? {
        guard let pbItems = pasteboard.pasteboardItems, !pbItems.isEmpty else {
            return nil
        }

        var capturedItems: [[NSPasteboard.PasteboardType: Data]] = []
        var totalBytes = 0

        for item in pbItems {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                // Avoid triggering slow/promised file transfers
                if type.rawValue.contains("promise") || type.rawValue.contains("NSFilesPromise") {
                    continue
                }
                if let data = item.data(forType: type) {
                    totalBytes += data.count
                    if totalBytes > Self.maxRestoreBytes {
                        return nil
                    }
                    dict[type] = data
                }
            }
            if !dict.isEmpty {
                capturedItems.append(dict)
            }
        }

        return capturedItems.isEmpty ? nil : ClipboardSnapshot(items: capturedItems)
    }

    private func restoreClipboardContents(_ snapshot: ClipboardSnapshot, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let newItems: [NSPasteboardItem] = snapshot.items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(newItems)
    }
}
