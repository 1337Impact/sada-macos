import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct UsageCard: View {
    @ObservedObject var coordinator: DictationCoordinator
    let onOpenSettings: () -> Void
    @State private var showCreditInfo = false

    var body: some View {
        let stats = coordinator.stats
        let budget = coordinator.settings.monthlyBudgetUSD
        let calendar = Calendar.current
        let now = Date()
        let today = coordinator.history.filter { calendar.isDate($0.createdAt, inSameDayAs: now) }
        let month = coordinator.history.filter { calendar.isDate($0.createdAt, equalTo: now, toGranularity: .month) }
        let budgetRatio = budget > 0 ? min(1.0, stats.monthCostUSD / budget) : 0

        return VStack(alignment: .leading, spacing: 16) {
            // Core usage stats card
            VStack(alignment: .leading, spacing: 11) {
                statLine(
                    value: FlowFormatters.compactWords(stats.totalWords),
                    label: "total words"
                )
                statLine(
                    value: "\(stats.totalDictations)",
                    label: stats.totalDictations == 1 ? "dictation" : "dictations"
                )
                statLine(
                    value: "\(stats.streakDays)",
                    label: "day streak"
                )
            }

            Divider()
                .background(FlowTheme.divider)

            // API Credit Used section
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(coordinator.history.costSummary)
                        .font(FlowTheme.editorialMetricFont(size: 22))
                        .foregroundStyle(FlowTheme.creditAccent)
                    Text("estimated cost")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(FlowTheme.textPrimary)

                    Button {
                        showCreditInfo.toggle()
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showCreditInfo, arrowEdge: .bottom) {
                        creditBreakdownPopover
                    }
                }

                VStack(alignment: .leading, spacing: 3.5) {
                    Text("Today: \(FlowFormatters.compactWords(stats.todayWords)) words · \(today.costSummary)")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)

                    if stats.totalInputTokens + stats.totalOutputTokens > 0 {
                        let totalToks = stats.totalInputTokens + stats.totalOutputTokens
                        let latencyText = stats.averageLatencyMs > 0 ? " · avg \(stats.averageLatencyMs)ms" : ""
                        Text("\(FlowFormatters.compactTokens(totalToks)) tokens\(latencyText)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.textMuted)
                    } else {
                        Text("Estimates exclude models without pricing.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if budget > 0 {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("This month")
                                .font(.system(size: 11))
                                .foregroundStyle(FlowTheme.textMuted)
                            Spacer()
                            Text("\(month.costSummary) / \(FlowFormatters.currency(budget))")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(FlowTheme.textSecondary)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(FlowTheme.pillTrack)
                                    .frame(height: 5)
                                Capsule()
                                    .fill(budgetRatio > 0.85 ? FlowTheme.warningAmber : FlowTheme.creditAccent)
                                    .frame(width: max(budgetRatio > 0 ? 5 : 0, geo.size.width * budgetRatio), height: 5)
                            }
                        }
                        .frame(height: 5)
                    }
                    .padding(.top, 4)
                }
            }

            Button {
                onOpenSettings()
            } label: {
                Text("Model & Billing Settings")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SubtleOutlineButtonStyle())
            .padding(.top, 2)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(FlowTheme.warmCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    private func statLine(value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(value)
                .font(FlowTheme.editorialMetricFont(size: 27))
                .foregroundStyle(FlowTheme.textPrimary)
                .monospacedDigit()
            Text(label)
                .font(.system(size: 13.5))
                .foregroundStyle(FlowTheme.textSecondary)
        }
    }

    private var creditBreakdownPopover: some View {
        let stats = coordinator.stats
        return VStack(alignment: .leading, spacing: 10) {
            Text("Credit & Token Breakdown")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(FlowTheme.textPrimary)

            VStack(alignment: .leading, spacing: 5) {
                popoverRow("Audio input tokens", FlowFormatters.compactTokens(stats.totalAudioTokens))
                popoverRow("Total input tokens", FlowFormatters.compactTokens(stats.totalInputTokens))
                popoverRow("Output tokens", FlowFormatters.compactTokens(stats.totalOutputTokens))
                popoverRow("Audio transcribed", FlowFormatters.durationString(stats.totalAudioSeconds))
                popoverRow("All-time estimate", coordinator.history.costSummary)
            }

            Divider()

            Text("Active model: \(coordinator.activeModelLabel)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FlowTheme.textPrimary)

            ForEach(
                Dictionary(grouping: coordinator.history.filter { !$0.isFailed }, by: \.modelLabel).sorted(by: {
                    $0.key < $1.key
                }), id: \.key
            ) { label, entries in
                popoverRow(label, "\(entries.count) uses · \(entries.costSummary)")
            }
            Text("Costs use configured per-minute rates or known Gemini token rates. Unpriced usage is excluded.")
                .font(.system(size: 11))
                .foregroundStyle(FlowTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 265)
    }

    private func popoverRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(FlowTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(FlowTheme.textPrimary)
        }
    }
}
