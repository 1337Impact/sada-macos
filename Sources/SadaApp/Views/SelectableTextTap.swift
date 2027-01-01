import AppKit
import SwiftUI

extension View {
    /// Calls `action` on a plain single click on selectable text.
    ///
    /// `.textSelection(.enabled)` puts an AppKit text view under the text that swallows clicks, so
    /// SwiftUI tap gestures on (or around) it never fire. This watches mouse events without consuming
    /// them: selection still works, and a click that selects nothing counts as a tap. Drags,
    /// double/triple clicks and modifier clicks are left to text selection.
    func onSelectableTextTap(perform action: @escaping () -> Void) -> some View {
        background(SelectableTextTapCatcher(action: action))
    }
}

private struct SelectableTextTapCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.action = action
    }

    final class CatcherView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?
        private var pendingClick = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard let window, event.window === window else { return }
            switch event.type {
            case .leftMouseDown:
                // Inside our text's frame, and actually landing on a text view (not something drawn over it,
                // e.g. a header the row has scrolled under). visibleRect is unreliable in SwiftUI hosts.
                let point = event.locationInWindow
                let hit = window.contentView?.hitTest(point)  // contentView's superview uses window coordinates
                let hitsText =
                    hit is NSText || hit is NSTextField
                    || hit.map { String(describing: type(of: $0)).contains("Text") } == true
                pendingClick =
                    event.clickCount == 1
                    && event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
                    && convert(bounds, to: nil).contains(point)
                    && hitsText
                guard pendingClick else { return }
                // The text view's selection tracking loop usually consumes the mouse-up, so check
                // once it finishes and the run loop is back in default mode.
                // If the button is still down or its mouse-up is still queued, the mouse-up branch resolves it.
                RunLoop.main.perform(inModes: [.default]) { [weak self] in
                    guard NSEvent.pressedMouseButtons & 1 == 0,
                        NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: false)
                            == nil
                    else { return }
                    self?.resolveClick()
                }
            case .leftMouseUp:
                // Seen only when no tracking loop ran; defer so the selection is final.
                guard pendingClick else { return }
                DispatchQueue.main.async { [weak self] in self?.resolveClick() }
            default:
                break
            }
        }

        private func resolveClick() {
            guard pendingClick else { return }
            pendingClick = false
            let selection = (window?.firstResponder as? NSTextView)?.selectedRange()
            if (selection?.length ?? 0) == 0 {
                action?()
            }
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { removeMonitor() }
    }
}
