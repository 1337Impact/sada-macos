import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct HomeView: View {
    enum TimeFilter: String, CaseIterable {
        case today = "Today"
        case past = "Past"
        case all = "All"
    }

    @ObservedObject var coordinator: DictationCoordinator
    var onOpenSettings: () -> Void

    @State private var filter: TimeFilter = .today
    @State private var searchText: String = ""
    @State private var isSearching: Bool = false
    @State private var copiedEntryID: UUID?
    @State private var expandedEntryID: UUID?

    private var filteredEntries: [TranscriptEntry] {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())

        let dateFiltered: [TranscriptEntry]
        switch filter {
        case .today:
            dateFiltered = coordinator.history.filter { $0.createdAt >= todayStart }
        case .past:
            dateFiltered = coordinator.history.filter { $0.createdAt < todayStart }
        case .all:
            dateFiltered = coordinator.history
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return dateFiltered }
        return dateFiltered.filter {
            $0.text.localizedCaseInsensitiveContains(query)
                || ($0.targetAppName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                Text(greeting)
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(FlowTheme.textPrimary)
                    .padding(.top, 2)

                // Two-column dashboard
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 22) {
                        quickActionCard
                        dictationsSection
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    UsageCard(coordinator: coordinator, onOpenSettings: onOpenSettings)
                        .frame(width: 244)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .background(FlowTheme.surface)
    }

    // MARK: - Quick Capture & Status Card

    private var quickActionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                // Segmented Today | Past | All filter
                HStack(spacing: 2) {
                    ForEach(TimeFilter.allCases, id: \.self) { option in
                        let isSelected = filter == option
                        Button {
                            filter = option
                        } label: {
                            Text(option.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                                .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? FlowTheme.surface : Color.clear)
                                        .shadow(
                                            color: isSelected ? Color.black.opacity(0.05) : .clear, radius: 1.5, x: 0,
                                            y: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.pillTrack)
                )

                Spacer()

                // Start / Stop button
                manualRecordButton
            }

            Divider()
                .background(FlowTheme.divider)

            statusBannerRow
            if !coordinator.liveTranscript.isEmpty {
                Text(coordinator.liveTranscript)
                    .font(.system(size: 15))
                    .foregroundStyle(FlowTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("live-transcript")
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(FlowTheme.warmCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var manualRecordButton: some View {
        switch coordinator.phase {
        case .recording:
            HStack(spacing: 8) {
                Button {
                    coordinator.cancelCurrentRecording()
                } label: {
                    Text("Cancel")
                }
                .buttonStyle(SubtleOutlineButtonStyle(compact: true))

                Button {
                    coordinator.toggleManualRecording()
                } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                        Text("Stop \(FlowFormatters.durationString(coordinator.activeRecordingSeconds))")
                            .monospacedDigit()
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(FlowTheme.recordingRed)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("stop-recording-button")
            }

        case .transcribing:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text("Transcribing…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(FlowTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )

        default:
            Button {
                coordinator.toggleManualRecording()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Start")
                }
            }
            .buttonStyle(SubtleOutlineButtonStyle(compact: true))
            .accessibilityIdentifier("start-recording-button")
            .disabled(!coordinator.hasActiveModel)
        }
    }

    @ViewBuilder
    private var statusBannerRow: some View {
        if case .recording = coordinator.phase {
            HStack(spacing: 14) {
                InlineWaveformView(bars: coordinator.waveformBars, color: FlowTheme.recordingRed)
                    .frame(width: 82, height: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Listening…")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text(
                        coordinator.isManualRecording
                            ? "Click Stop when finished, or press Esc to cancel."
                            : "Release ⌃ Control + ⌥ Option to transcribe & paste."
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()
            }
        } else if case .error(let message) = coordinator.phase {
            errorStatusRow(message: message, showDismiss: false)
        } else if let persistedError = coordinator.lastErrorMessage {
            errorStatusRow(message: persistedError, showDismiss: true)
        } else if !coordinator.hasActiveModel {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.creditTint)
                        .frame(width: 34, height: 34)
                    Image(systemName: "key.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(FlowTheme.creditAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect a transcription provider")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Choose a provider and model in Settings to start dictating.")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()

                Button("Configure", action: onOpenSettings)
                    .buttonStyle(DarkPrimaryButtonStyle())
            }
        } else if !coordinator.permissions.microphone.isGranted {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.warningAmber.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(FlowTheme.warningAmber)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Microphone Access")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Required so Sada can capture speech when you hold ⌃⌥.")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()

                Button("Allow") {
                    Task { await coordinator.requestMicrophonePermission() }
                }
                .buttonStyle(DarkPrimaryButtonStyle())
            }
        } else if !coordinator.permissions.accessibility {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.creditTint)
                        .frame(width: 34, height: 34)
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(FlowTheme.creditAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Enable Global Hotkey & Auto-Paste")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Grant Accessibility so Control + Option works in every app and pastes at your cursor.")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()

                Button("Enable") {
                    coordinator.requestAccessibilityPermission()
                }
                .buttonStyle(DarkPrimaryButtonStyle())
            }
        } else {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.readyGreen.opacity(0.12))
                        .frame(width: 34, height: 34)
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(FlowTheme.readyGreen)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Hold")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        KeycapBadge(text: "⌃ Control")
                        Text("+")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textMuted)
                        KeycapBadge(text: "⌥ Option")
                        Text("to dictate")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                    }
                    Text("Local & fast · \(coordinator.settings.dictationStyle.displayName) · Auto-paste ready")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                Spacer()
            }
        }
    }

    private func errorStatusRow(message: String, showDismiss: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16))
                .foregroundStyle(FlowTheme.warningAmber)

            VStack(alignment: .leading, spacing: 2) {
                Text("Last dictation issue")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()

            if !coordinator.hasActiveModel {
                Button("Settings", action: onOpenSettings)
                    .buttonStyle(DarkPrimaryButtonStyle(compact: true))
            } else if showDismiss {
                Button("Dismiss") {
                    coordinator.dismissLastError()
                }
                .buttonStyle(SubtleOutlineButtonStyle(compact: true))
            }
        }
    }

    // MARK: - Dictations Feed

    private var dictationsSectionTitle: String {
        switch filter {
        case .today: return "TODAY'S DICTATIONS"
        case .past: return "PAST DICTATIONS"
        case .all: return "ALL DICTATIONS"
        }
    }

    private var dictationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(dictationsSectionTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(FlowTheme.textSecondary)

                Text(coordinator.activeModelLabel)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FlowTheme.textMuted)

                Spacer()

                if isSearching {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.textMuted)
                        TextField("Search transcripts…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .frame(width: 155)
                        Button {
                            searchText = ""
                            isSearching = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(FlowTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(FlowTheme.warmCard)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(FlowTheme.border, lineWidth: 1)
                    )
                } else {
                    Button {
                        isSearching = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 13))
                            .foregroundStyle(FlowTheme.textSecondary)
                            .padding(5)
                    }
                    .buttonStyle(.plain)
                    .help("Search dictations")
                }
            }

            if filteredEntries.isEmpty {
                emptyFeedState
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                        TranscriptRowView(
                            entry: entry,
                            showDate: filter != .today,
                            isCopied: copiedEntryID == entry.id,
                            isExpanded: expandedEntryID == entry.id,
                            onTap: {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    expandedEntryID = (expandedEntryID == entry.id) ? nil : entry.id
                                }
                            },
                            onCopy: {
                                coordinator.copyEntry(entry)
                                copiedEntryID = entry.id
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                    if copiedEntryID == entry.id {
                                        copiedEntryID = nil
                                    }
                                }
                            },
                            onDelete: {
                                coordinator.deleteEntry(entry)
                            },
                            isRetrying: coordinator.retryingEntryIDs.contains(entry.id),
                            onRetry: { coordinator.retryEntry(entry) }
                        )

                        if index < filteredEntries.count - 1 {
                            Divider()
                                .background(FlowTheme.divider)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(FlowTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(FlowTheme.border, lineWidth: 1)
                )
            }
        }
    }

    private var emptyFeedState: some View {
        VStack(spacing: 10) {
            Image(systemName: "waveform.circle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(FlowTheme.textMuted)

            Text(searchText.isEmpty ? "No dictations here yet" : "No matching transcripts")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)

            Text(
                searchText.isEmpty
                    ? "Hold Control + Option anywhere on your Mac and speak, or click Start above."
                    : "Try a different keyword or switch between Today, Past, and All."
            )
            .font(.system(size: 12.5))
            .foregroundStyle(FlowTheme.textSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 20)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(FlowTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }
}

// MARK: - Inline Live Waveform

struct InlineWaveformView: View {
    let bars: [Float]
    let color: Color

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, value in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5, height: max(4, CGFloat(value) * 22))
                    .animation(.linear(duration: 0.06), value: value)
            }
        }
    }
}
