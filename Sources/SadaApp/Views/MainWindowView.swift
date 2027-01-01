import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

enum NavigationTab: String, CaseIterable, Identifiable {
    case home
    case history
    case dictionary
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Home"
        case .history: return "History"
        case .dictionary: return "Dictionary"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "book.closed"
        case .settings: return "gearshape"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var coordinator: DictationCoordinator
    @State private var selectedTab: NavigationTab = .home

    var body: some View {
        ZStack {
            FlowTheme.canvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 204)

                    // Rounded pure-white main panel
                    ZStack {
                        FlowTheme.surface
                        activeTabView
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(FlowTheme.border, lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.025), radius: 8, x: 0, y: 2)
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .preferredColorScheme(.light)
        .onAppear {
            coordinator.refreshPermissionsAndDevices()
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            // Space reserved for macOS window traffic lights
            Spacer()
                .frame(width: 68)

            Spacer()

            statusPill
                .padding(.trailing, 14)
        }
        .frame(height: 40)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch coordinator.phase {
        case .recording:
            HStack(spacing: 7) {
                Circle()
                    .fill(FlowTheme.recordingRed)
                    .frame(width: 7, height: 7)
                Text("Recording \(FlowFormatters.durationString(coordinator.activeRecordingSeconds))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.recordingRed)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(FlowTheme.recordingRed.opacity(0.11))
            )

        case .transcribing:
            HStack(spacing: 7) {
                ProgressView()
                    .controlSize(.mini)
                Text("Transcribing…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.creditAccent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(FlowTheme.creditTint)
            )

        default:
            Button {
                if !coordinator.hasActiveModel || !coordinator.permissions.allGranted {
                    selectedTab = .settings
                }
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(readinessDotColor)
                        .frame(width: 7, height: 7)
                    Text(readinessLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(readinessTextColor)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(readinessPillBackground)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var readinessDotColor: Color {
        if !coordinator.hasActiveModel || !coordinator.permissions.microphone.isGranted {
            return FlowTheme.warningAmber
        }
        return FlowTheme.readyGreen
    }

    private var readinessTextColor: Color {
        if !coordinator.hasActiveModel || !coordinator.permissions.microphone.isGranted {
            return FlowTheme.warningAmber
        }
        return FlowTheme.creditAccent
    }

    private var readinessPillBackground: Color {
        if !coordinator.hasActiveModel || !coordinator.permissions.microphone.isGranted {
            return FlowTheme.warningAmber.opacity(0.12)
        }
        return FlowTheme.creditTint
    }

    private var readinessLabel: String {
        if !coordinator.hasActiveModel {
            return "Select a Model"
        }
        if !coordinator.permissions.microphone.isGranted {
            return "Allow Microphone"
        }
        if !coordinator.permissions.accessibility {
            return "Ready (Clipboard) · ⌃⌥"
        }
        return "Ready · Hold ⌃⌥"
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header
            HStack(spacing: 9) {
                FlowBrandIcon(color: FlowTheme.textPrimary, height: 15)
                Text("Sada")
                    .font(.system(size: 17, weight: .bold, design: .default))
                    .tracking(-0.3)
                    .foregroundStyle(FlowTheme.textPrimary)
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
            .padding(.bottom, 20)

            // Primary Nav
            VStack(spacing: 3) {
                ForEach([NavigationTab.home, .history, .dictionary], id: \.self) { tab in
                    sidebarItem(tab)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            // Compact local hotkey reminder card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    KeycapBadge(text: "⌃ Control")
                    Text("+")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(FlowTheme.textMuted)
                    KeycapBadge(text: "⌥ Option")
                }

                Text("Hold both keys anywhere to speak. Release to transcribe & paste.")
                    .font(.system(size: 11))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(1.5)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(FlowTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(FlowTheme.border, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            Divider()
                .background(FlowTheme.divider)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)

            // Settings pinned to the bottom of the sidebar
            VStack(spacing: 3) {
                sidebarItem(.settings)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
    }

    private func sidebarItem(_ tab: NavigationTab) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)

                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? FlowTheme.textPrimary : FlowTheme.textSecondary)

                Spacer()

                if tab == .settings && !coordinator.hasActiveModel {
                    Circle()
                        .fill(FlowTheme.warningAmber)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? FlowTheme.sidebarActive : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tab-\(tab.rawValue)")
    }

    // MARK: - Active Tab Content

    @ViewBuilder
    private var activeTabView: some View {
        switch selectedTab {
        case .home:
            HomeView(coordinator: coordinator, onOpenSettings: { selectedTab = .settings })
        case .history:
            HistoryView(coordinator: coordinator)
        case .dictionary:
            DictionaryView(coordinator: coordinator)
        case .settings:
            SettingsView(coordinator: coordinator)
        }
    }
}
