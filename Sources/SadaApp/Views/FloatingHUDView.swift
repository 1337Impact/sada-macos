import AppKit
import Combine
import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

/// Floating dark pill overlay anchored near bottom-center of the active screen.
struct FloatingHUDView: View {
    @ObservedObject var coordinator: DictationCoordinator

    var body: some View {
        Group {
            switch coordinator.phase {
            case .idle:
                EmptyView()

            case .recording(let startedAt):
                TimelineView(.periodic(from: startedAt, by: 0.1)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                    let pulse = (Int(elapsed * 2.5) % 2) == 0

                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(FlowTheme.recordingRed.opacity(pulse ? 0.35 : 0.12))
                                .frame(width: 14, height: 14)
                                .animation(.easeInOut(duration: 0.35), value: pulse)
                            Circle()
                                .fill(FlowTheme.recordingRed)
                                .frame(width: 8, height: 8)
                        }

                        HStack(alignment: .center, spacing: 2.5) {
                            ForEach(Array(coordinator.waveformBars.enumerated()), id: \.offset) { _, level in
                                Capsule()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: 2.6, height: max(4, CGFloat(level) * 20))
                                    .animation(.linear(duration: 0.055), value: level)
                            }
                        }
                        .frame(height: 22)

                        if coordinator.activeProvider?.usesRealtime(coordinator.activeModel) == true {
                            Text(coordinator.liveTranscript.isEmpty ? "Listening…" : coordinator.liveTranscript)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .frame(width: 280, alignment: .leading)
                        }
                        Text(FlowFormatters.durationString(elapsed))
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.white.opacity(0.84))
                            .frame(minWidth: 40, alignment: .trailing)
                            .fixedSize()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(hudCapsuleBackground)
                }

            case .transcribing:
                HStack(spacing: 9) {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                    Text("Transcribing…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(hudCapsuleBackground)

            case .completed(_, let autoPasted):
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(red: 0.30, green: 0.84, blue: 0.54))
                    Text(autoPasted ? "Pasted" : "Copied to clipboard")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.95))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(hudCapsuleBackground)

            case .error(let message):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.30))
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.94))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 420, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(hudCapsuleBackground)
            }
        }
        .padding(8)
    }

    private var hudCapsuleBackground: some View {
        Capsule(style: .continuous)
            .fill(Color(red: 0.09, green: 0.09, blue: 0.095).opacity(0.94))
            .overlay(
                Capsule(style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
    }
}

/// Manages a non-activating floating `NSPanel` so the HUD displays above every app without ever stealing focus.
@MainActor
final class FloatingHUDController {
    private let coordinator: DictationCoordinator
    private var panel: NSPanel?
    private var hostingView: NSHostingView<FloatingHUDView>?
    private var cancellable: AnyCancellable?

    init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
        observePhase()
    }

    private func observePhase() {
        cancellable = coordinator.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                self?.updateVisibility(for: phase)
            }
    }

    private func updateVisibility(for phase: DictationPhase) {
        guard coordinator.settings.showFloatingHUD else {
            hide()
            return
        }

        switch phase {
        case .idle:
            hide()
        case .recording, .transcribing, .completed, .error:
            show()
        }
    }

    private func show() {
        let panel = ensurePanel()
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, let hostingView = self.hostingView else { return }
            hostingView.layoutSubtreeIfNeeded()
            let size = hostingView.fittingSize
            let targetSize = NSSize(width: max(168, size.width), height: max(54, size.height))
            self.positionPanel(panel, size: targetSize)

            if !panel.isVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.14
                    panel.animator().alphaValue = 1
                }
            } else {
                panel.alphaValue = 1
            }
        }
    }

    private func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 0
            },
            completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, case .idle = self.coordinator.phase else { return }
                    panel?.orderOut(nil)
                }
            })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }

        let rootView = FloatingHUDView(coordinator: coordinator)
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = true

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 60),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.ignoresMouseEvents = true
        newPanel.hidesOnDeactivate = false
        newPanel.contentView = hosting

        self.hostingView = hosting
        self.panel = newPanel
        return newPanel
    }

    private func positionPanel(_ panel: NSPanel, size: NSSize) {
        // Place at bottom-center of the screen containing the cursor (or main screen)
        let mouseLocation = NSEvent.mouseLocation
        let screen =
            NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let visibleFrame = screen?.visibleFrame else { return }
        let x = visibleFrame.midX - (size.width / 2.0)
        let y = visibleFrame.minY + 36
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
