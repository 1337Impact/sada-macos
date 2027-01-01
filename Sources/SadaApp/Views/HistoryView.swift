import AppKit
import SwiftUI
import UniformTypeIdentifiers

#if canImport(SadaCore)
    import SadaCore
#endif

struct HistoryView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @State private var searchText: String = ""
    @State private var copiedEntryID: UUID?
    @State private var expandedEntryID: UUID?
    @State private var confirmClearAll: Bool = false

    private struct DayGroup: Identifiable {
        let id: Date
        let title: String
        let entries: [TranscriptEntry]
    }

    private var groupedEntries: [DayGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching =
            query.isEmpty
            ? coordinator.history
            : coordinator.history.filter {
                $0.text.localizedCaseInsensitiveContains(query) || $0.modelLabel.localizedCaseInsensitiveContains(query)
                    || ($0.targetAppName?.localizedCaseInsensitiveContains(query) ?? false)
            }

        let cal = Calendar.current
        let grouped = Dictionary(grouping: matching) { cal.startOfDay(for: $0.createdAt) }
        let sortedDays = grouped.keys.sorted(by: >)

        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d, yyyy"

        return sortedDays.map { day in
            let title: String
            if cal.isDateInToday(day) {
                title = "TODAY"
            } else if cal.isDateInYesterday(day) {
                title = "YESTERDAY"
            } else {
                title = formatter.string(from: day).uppercased()
            }
            return DayGroup(id: day, title: title, entries: grouped[day] ?? [])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header + Search + Export
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("History")
                            .font(.system(size: 22, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(FlowTheme.textPrimary)

                        Text(
                            "\(FlowFormatters.compactWords(coordinator.stats.totalWords)) words across \(coordinator.stats.totalDictations) dictations · \(coordinator.history.costSummary) known costs"
                        )
                        .font(.system(size: 12.5))
                        .foregroundStyle(FlowTheme.textSecondary)
                    }

                    Spacer()

                    if !coordinator.history.isEmpty {
                        Menu {
                            Button("Export as Plain Text (.txt)") { exportText() }
                            Button("Export as JSON (.json)") { exportJSON() }
                            Divider()
                            Button("Clear All History…", role: .destructive) {
                                confirmClearAll = true
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 12))
                                Text("Export")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(FlowTheme.surface)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(FlowTheme.border, lineWidth: 1)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                // Search bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(FlowTheme.textMuted)
                    TextField("Search all transcripts, apps, or models…", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(FlowTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(FlowTheme.warmCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(FlowTheme.border, lineWidth: 1)
                )
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 16)

            Divider()
                .background(FlowTheme.divider)

            // Scrollable Grouped List
            if groupedEntries.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(FlowTheme.textMuted)
                    Text(searchText.isEmpty ? "Your transcript history is empty" : "No results for \"\(searchText)\"")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)
                    Text("Every dictation is stored privately on your Mac.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(FlowTheme.textSecondary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(groupedEntries) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(group.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(0.6)
                                        .foregroundStyle(FlowTheme.textSecondary)

                                    let dayWords = group.entries.reduce(0) { $0 + $1.wordCount }
                                    let dayCost = group.entries.costSummary
                                    Text("· \(dayWords) words · \(dayCost)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(FlowTheme.textMuted)
                                }

                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { idx, entry in
                                        TranscriptRowView(
                                            entry: entry,
                                            showDate: false,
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

                                        if idx < group.entries.count - 1 {
                                            Divider().background(FlowTheme.divider)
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
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                }
            }
        }
        .background(FlowTheme.surface)
        .alert("Clear all transcript history?", isPresented: $confirmClearAll) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                coordinator.clearAllHistory()
            }
        } message: {
            Text("This deletes all saved transcripts and resets your local word and credit counters.")
        }
    }

    private func exportText() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "sada-transcripts.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text = coordinator.store.exportHistoryAsPlainText(coordinator.history)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "sada-transcripts.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let data = try? coordinator.store.exportHistoryAsJSON(coordinator.history) {
            try? data.write(to: url, options: [.atomic])
        }
    }
}
