import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: DictationCoordinator
    var onOpenMainWindow: () -> Void
    var onQuit: () -> Void

    @State private var copiedLatest = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 7) {
                    FlowBrandIcon(color: FlowTheme.textPrimary, height: 13)
                    Text("Sada")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(FlowTheme.textPrimary)
                }

                Spacer()

                statusBadge
            }

            // Compact stats strip
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(FlowFormatters.compactWords(coordinator.stats.totalWords))
                        .font(FlowTheme.editorialMetricFont(size: 20))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("total words")
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.history.costSummary)
                        .font(FlowTheme.editorialMetricFont(size: 20))
                        .foregroundStyle(FlowTheme.creditAccent)
                    Text("estimated cost")
                        .font(.system(size: 11))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(FlowTheme.warmCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )

            // Hotkey hint
            HStack(spacing: 5) {
                Text("Hold")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textSecondary)
                KeycapBadge(text: "⌃ Control")
                Text("+")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textMuted)
                KeycapBadge(text: "⌥ Option")
                Text("anywhere")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textSecondary)
            }

            Divider()

            VStack(spacing: 4) {
                menuActionButton(
                    title: isRecording ? "Stop Recording" : "Start Dictation",
                    icon: isRecording ? "stop.circle.fill" : "record.circle",
                    tint: isRecording ? FlowTheme.recordingRed : FlowTheme.textPrimary
                ) {
                    coordinator.toggleManualRecording()
                }

                if coordinator.history.contains(where: { !$0.isFailed }) {
                    menuActionButton(
                        title: copiedLatest ? "Copied Last Transcript" : "Copy Last Transcript",
                        icon: copiedLatest ? "checkmark" : "doc.on.doc",
                        tint: copiedLatest ? FlowTheme.readyGreen : FlowTheme.textPrimary
                    ) {
                        if coordinator.copyLastTranscript() {
                            copiedLatest = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                                copiedLatest = false
                            }
                        }
                    }
                }

                menuActionButton(title: "Open Sada", icon: "macwindow") {
                    onOpenMainWindow()
                }

                Divider().padding(.vertical, 3)

                menuActionButton(title: "Quit Sada", icon: "power", tint: FlowTheme.textSecondary) {
                    onQuit()
                }
            }
        }
        .padding(14)
        .frame(width: 268)
        .background(FlowTheme.surface)
        .preferredColorScheme(.light)
    }

    private var isRecording: Bool {
        if case .recording = coordinator.phase { return true }
        return false
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch coordinator.phase {
        case .recording:
            Text("Recording")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(FlowTheme.recordingRed)
        case .transcribing:
            Text("Transcribing…")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(FlowTheme.creditAccent)
        default:
            Text(coordinator.isReadyForDictation ? "Ready" : "Setup needed")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(coordinator.isReadyForDictation ? FlowTheme.readyGreen : FlowTheme.warningAmber)
        }
    }

    private func menuActionButton(
        title: String,
        icon: String,
        tint: Color = FlowTheme.textPrimary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5))
                    .frame(width: 16)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(tint)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
