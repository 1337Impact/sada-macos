import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct TranscriptRowView: View {
    let entry: TranscriptEntry
    let showDate: Bool
    let isCopied: Bool
    let isExpanded: Bool
    let onTap: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void
    var isRetrying: Bool = false
    var onRetry: (() -> Void)? = nil

    @State private var isHovering = false

    private var timeLabel: String {
        if showDate {
            let f = DateFormatter()
            f.dateFormat = "MMM d"
            return "\(f.string(from: entry.createdAt))\n\(FlowFormatters.timeString(entry.createdAt))"
        }
        return FlowFormatters.timeString(entry.createdAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text(timeLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textMuted)
                    .frame(width: 66, alignment: .leading)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 6) {
                    if let reason = entry.failureReason {
                        failureContent(reason: reason)
                    } else {
                        Text(entry.text)
                            .font(.system(size: 13.5))
                            .foregroundStyle(FlowTheme.textPrimary)
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .onSelectableTextTap(perform: onTap)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if isExpanded && !entry.isFailed {
                        TranscriptMetaLine(entry: entry)
                            .padding(.top, 2)
                            .transition(.opacity)
                    }
                }

                if entry.isFailed, let onRetry {
                    Button(action: onRetry) {
                        Group {
                            if isRetrying {
                                ProgressView().controlSize(.small).scaleEffect(0.7)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(FlowTheme.textPrimary)
                            }
                        }
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(FlowTheme.warmCard)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(FlowTheme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isRetrying)
                    .accessibilityIdentifier("retry-dictation")
                    .help(isRetrying ? "Retrying…" : "Retry with the model selected in Settings")
                }

                // Hover actions
                HStack(spacing: 4) {
                    if !entry.isFailed {
                        Button(action: onCopy) {
                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isCopied ? FlowTheme.readyGreen : FlowTheme.textSecondary)
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(FlowTheme.warmCard)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Copy transcript")
                    }

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.textMuted)
                            .frame(width: 26, height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(FlowTheme.warmCard)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Delete entry")
                }
                .opacity(isHovering || isCopied || isExpanded ? 1 : 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(isHovering ? FlowTheme.warmCard.opacity(0.45) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
        }
    }

    private func failureContent(reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11.5))
                Text(isRetrying ? "Retrying…" : "Transcription failed")
                    .font(.system(size: 13, weight: .semibold))
                if let count = entry.retryCount, count > 0, !isRetrying {
                    Text("· \(count) \(count == 1 ? "retry" : "retries")")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FlowTheme.textMuted)
                }
            }
            .foregroundStyle(FlowTheme.recordingRed)
            Text(reason)
                .font(.system(size: 12))
                .foregroundStyle(FlowTheme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(FlowFormatters.durationString(entry.audioDurationSeconds)) recording · \(entry.modelDisplayName)")
                .font(.system(size: 11))
                .foregroundStyle(FlowTheme.textMuted)
        }
    }
}

// MARK: - Transcript Metadata Line

/// Compact metadata under an expanded transcript: a model chip with the provider's mark,
/// then icon-and-value stats that wrap as whole items instead of squeezing.
struct TranscriptMetaLine: View {
    let entry: TranscriptEntry

    var body: some View {
        FlowLayout(spacing: 12, lineSpacing: 6) {
            modelChip
            stat("text.alignleft", "\(entry.wordCount) words", help: "Word count")
            stat("waveform", FlowFormatters.durationString(entry.audioDurationSeconds), help: "Audio duration")
            stat("bolt", "\(entry.latencyMs)ms", help: "Transcription latency")
            if entry.costUnavailable == true {
                stat("dollarsign.circle", "Unpriced", help: "No price is known for this model")
            } else {
                stat("dollarsign.circle", FlowFormatters.currency(entry.estimatedCostUSD), help: "Estimated cost")
            }
            if let app = entry.targetAppName, !app.isEmpty {
                appStat(app)
            }
        }
    }

    private var modelChip: some View {
        HStack(spacing: 5) {
            ProviderMark(brand: ProviderBrand(providerName: entry.providerName, modelId: entry.modelId))
                .frame(width: 11, height: 11)
            Text(entry.modelDisplayName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(FlowTheme.warmCard))
        .overlay(Capsule().stroke(FlowTheme.border, lineWidth: 0.75))
        .help("\(entry.providerName ?? "Google AI Studio") · \(entry.modelId)")
    }

    private func stat(_ symbol: String, _ text: String, help: String) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(FlowTheme.textMuted)
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(FlowTheme.textSecondary)
                .lineLimit(1)
        }
        .fixedSize()
        .help(help)
    }

    private func appStat(_ name: String) -> some View {
        HStack(spacing: 4) {
            if let icon = AppIconCache.icon(named: name) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 13, height: 13)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(FlowTheme.textMuted)
            }
            Text(name)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(FlowTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help("Dictated into \(name)")
    }
}

// MARK: - App Icons

@MainActor
enum AppIconCache {
    private static var cache: [String: NSImage?] = [:]

    /// Looks up an app's icon from its display name: running apps first, then the usual Applications folders.
    static func icon(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        var icon = NSWorkspace.shared.runningApplications.first { $0.localizedName == name }?.icon
        if icon == nil {
            let dirs = [
                "/Applications", "/System/Applications", "/System/Applications/Utilities",
                NSHomeDirectory() + "/Applications",
            ]
            if let path = dirs.map({ "\($0)/\(name).app" }).first(where: { FileManager.default.fileExists(atPath: $0) })
            {
                icon = NSWorkspace.shared.icon(forFile: path)
            }
        }
        cache[name] = icon
        return icon
    }
}

// MARK: - Flow Layout

/// Lays subviews out left to right, wrapping whole items onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(maxWidth: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, maxWidth)
            if x > 0, x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        // Vertically centre items within each line.
        var lineStart = 0
        for i in frames.indices where i == frames.count - 1 || frames[i + 1].minY != frames[i].minY {
            let line = frames[lineStart...i]
            let height = line.map(\.height).max() ?? 0
            for j in lineStart...i { frames[j].origin.y += (height - frames[j].height) / 2 }
            lineStart = i + 1
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }
}
