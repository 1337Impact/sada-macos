import AppKit
import ServiceManagement
import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

struct SettingsView: View {
    @ObservedObject var coordinator: DictationCoordinator

    @State private var providerEditor: ProviderEditorTarget?
    @State private var providerToRemove: ProviderConfig?
    @State private var providerError: String?
    @State private var budgetString: String = ""
    @State private var launchAtLogin: Bool = false
    @State private var launchAtLoginError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(FlowTheme.textPrimary)

                    Text("Manage transcription providers and dictation preferences.")
                        .font(.system(size: 13))
                        .foregroundStyle(FlowTheme.textSecondary)
                }

                providersSection
                dictationPreferencesSection
                permissionsSection
                localStorageSection
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 740, alignment: .leading)
        }
        .background(FlowTheme.surface)
        .onAppear {
            coordinator.refreshPermissionsAndDevices()
            budgetString =
                coordinator.settings.monthlyBudgetUSD > 0
                ? String(format: "%.2f", coordinator.settings.monthlyBudgetUSD)
                : ""
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    private var providersSection: some View {
        settingsCard(
            title: "Transcription Providers",
            subtitle: "Recordings are sent to your active provider. API keys are stored in plain text on this Mac."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if coordinator.providers.isEmpty {
                    Text("Add a provider to select a model for dictation.")
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                } else {
                    Picker("Active Model", selection: activeModelSelection) {
                        Text("Choose a model").tag(Optional<ProviderModelSelection>.none)
                        ForEach(coordinator.providers) { provider in
                            ForEach(provider.models, id: \.self) { model in
                                Text("\(provider.name) · \(model)")
                                    .tag(Optional(ProviderModelSelection(providerID: provider.id, model: model)))
                            }
                        }
                    }
                    .accessibilityIdentifier("active-model-picker")
                    if let provider = coordinator.activeProvider {
                        Text(
                            provider.format == .gemini && provider.usesRealtime(coordinator.activeModel)
                                ? "Streams audio to Gemini Live. Only your speech is pasted. Cleanup styles and dictionary hints are unavailable."
                                : provider.format.capabilityDescription
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        Text(activePriceDescription)
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                            .accessibilityIdentifier("active-model-price")
                    }

                    ForEach(coordinator.providers) { provider in
                        Divider().background(FlowTheme.divider)
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(provider.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(FlowTheme.textPrimary)
                                Text(
                                    "\(provider.format.displayName) · \(provider.models.count) model\(provider.models.count == 1 ? "" : "s")"
                                )
                                .font(.system(size: 12))
                                .foregroundStyle(FlowTheme.textSecondary)
                            }
                            Spacer()
                            Button("Edit") {
                                providerEditor = ProviderEditorTarget(provider: provider)
                            }
                            .accessibilityLabel("Edit \(provider.name)")
                            .buttonStyle(SubtleOutlineButtonStyle(compact: true))
                            Button("Delete") {
                                providerToRemove = provider
                            }
                            .accessibilityLabel("Delete \(provider.name)")
                            .buttonStyle(SubtleOutlineButtonStyle(compact: true))
                        }
                    }
                }

                Divider().background(FlowTheme.divider)
                Toggle("Update model prices online daily", isOn: $coordinator.settings.updatePricesOnline)
                    .onChange(of: coordinator.settings.updatePricesOnline) { _, enabled in
                        if enabled { coordinator.updatePrices() }
                    }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(priceListStatus)
                        .font(.system(size: 12))
                        .foregroundStyle(
                            coordinator.priceUpdateError == nil ? FlowTheme.textSecondary : FlowTheme.warningAmber
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(coordinator.isUpdatingPrices ? "Updating…" : "Update Now") {
                        coordinator.updatePrices(force: true)
                    }
                    .disabled(coordinator.isUpdatingPrices)
                    .buttonStyle(SubtleOutlineButtonStyle(compact: true))
                }

                if let providerError {
                    Text(providerError)
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.warningAmber)
                }

                Button("Add Provider") {
                    providerEditor = ProviderEditorTarget(provider: nil)
                }
                .buttonStyle(DarkPrimaryButtonStyle(compact: true))
                .accessibilityIdentifier("add-provider")
            }
        }
        .sheet(item: $providerEditor) { target in
            ProviderEditor(coordinator: coordinator, provider: target.provider)
        }
        .alert(
            "Delete provider?",
            isPresented: Binding(
                get: { providerToRemove != nil },
                set: { if !$0 { providerToRemove = nil } }
            ), presenting: providerToRemove
        ) { provider in
            Button("Delete", role: .destructive) {
                updateProviders { try coordinator.removeProvider(provider) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { provider in
            Text("Delete \(provider.name) and its saved API key?")
        }
    }

    private var activePriceDescription: String {
        guard let resolved = coordinator.activePrice else {
            return "Price unknown. Enter a per-minute rate in Edit to track costs."
        }
        let source: String
        switch resolved.source {
        case .custom: source = "your per-minute rate"
        case .online: source = "online price list"
        case .builtIn: source = "built-in prices"
        }
        return "Estimated price: \(resolved.price.summary) (\(source))"
    }

    private var priceListStatus: String {
        if let error = coordinator.priceUpdateError { return error }
        let origin = "Prices come from LiteLLM's public list on GitHub. No audio, text or keys are sent."
        guard let updated = coordinator.pricesUpdatedAt else {
            return origin + " Using built-in prices until the first update."
        }
        let age = RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: Date())
        return origin + " Updated \(age)."
    }

    private var activeModelSelection: Binding<ProviderModelSelection?> {
        Binding {
            coordinator.activeProvider.map {
                ProviderModelSelection(providerID: $0.id, model: coordinator.activeModel)
            }
        } set: { selection in
            guard let selection,
                let provider = coordinator.providers.first(where: { $0.id == selection.providerID })
            else { return }
            updateProviders { try coordinator.select(provider: provider, model: selection.model) }
        }
    }

    private func updateProviders(_ update: () throws -> Void) {
        do {
            try update()
            providerError = nil
        } catch {
            providerError = error.localizedDescription
        }
    }

    // MARK: - Dictation Preferences

    private var dictationPreferencesSection: some View {
        settingsCard(title: "Dictation & Behavior", subtitle: "Push-to-talk trigger and formatting preferences.") {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global Trigger Hotkey")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text("Hold both keys to record, release to transcribe. Press Esc to cancel.")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        KeycapBadge(text: "⌃ Control")
                        Text("+").foregroundStyle(FlowTheme.textMuted)
                        KeycapBadge(text: "⌥ Option")
                    }
                }

                Divider().background(FlowTheme.divider)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dictation Style")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text(coordinator.settings.dictationStyle.description)
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                    }
                    Spacer()
                    Picker("", selection: $coordinator.settings.dictationStyle) {
                        ForEach(DictationStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                Divider().background(FlowTheme.divider)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Microphone Input")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text("Only active while you are holding Control + Option.")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                    }
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { coordinator.settings.preferredInputDeviceUID ?? "" },
                            set: { coordinator.settings.preferredInputDeviceUID = $0.isEmpty ? nil : $0 }
                        )
                    ) {
                        Text("System Default").tag("")
                        ForEach(coordinator.inputDevices) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 200)
                }

                Divider().background(FlowTheme.divider)

                VStack(alignment: .leading, spacing: 9) {
                    Toggle("Auto-paste transcript into the active app", isOn: $coordinator.settings.autoPasteEnabled)
                    Toggle(
                        "Restore previous clipboard contents after pasting",
                        isOn: $coordinator.settings.restoreClipboardAfterPaste
                    )
                    .disabled(!coordinator.settings.autoPasteEnabled)
                    Toggle("Show floating recording pill overlay", isOn: $coordinator.settings.showFloatingHUD)
                    Toggle("Mute background audio while recording", isOn: $coordinator.settings.muteBackgroundAudio)
                        .accessibilityIdentifier("mute-during-recording")
                        .help("Silence system output until recording stops. Playback continues in the background.")
                    Toggle("Play subtle start/finish sound cues", isOn: $coordinator.settings.playSoundCues)
                    Toggle(
                        "Launch Sada automatically at macOS login",
                        isOn: Binding(
                            get: { launchAtLogin },
                            set: { newValue in
                                toggleLaunchAtLogin(newValue)
                            }
                        ))
                    if let err = launchAtLoginError {
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.warningAmber)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.system(size: 13))
                .foregroundStyle(FlowTheme.textPrimary)

                Divider().background(FlowTheme.divider)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Monthly Credit Budget Indicator (USD)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FlowTheme.textPrimary)
                        Text("Visual reference bar on Home (set 0 to hide).")
                            .font(.system(size: 12))
                            .foregroundStyle(FlowTheme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Text("$")
                            .font(.system(size: 13))
                            .foregroundStyle(FlowTheme.textSecondary)
                        TextField("5.00", text: $budgetString)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13, design: .monospaced))
                            .frame(width: 70)
                            .onChange(of: budgetString) { _, newValue in
                                if let parsed = Double(newValue.trimmingCharacters(in: .whitespaces)), parsed >= 0 {
                                    coordinator.settings.monthlyBudgetUSD = parsed
                                } else if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                                    coordinator.settings.monthlyBudgetUSD = 0
                                }
                            }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(FlowTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(FlowTheme.border, lineWidth: 1)
                    )
                }
            }
        }
    }

    // MARK: - macOS Permissions

    private var permissionsSection: some View {
        settingsCard(
            title: "macOS Permissions", subtitle: "Needed for voice recording and pasting directly into other apps."
        ) {
            VStack(spacing: 12) {
                permissionRow(
                    title: "Microphone",
                    description: "Captures your voice while holding Control + Option.",
                    isGranted: coordinator.permissions.microphone.isGranted,
                    actionTitle: coordinator.permissions.microphone == .denied ? "Open Settings" : "Allow"
                ) {
                    Task { await coordinator.requestMicrophonePermission() }
                }

                Divider().background(FlowTheme.divider)

                permissionRow(
                    title: "Accessibility",
                    description: "Allows pasting transcripts into any app and canceling with Esc.",
                    isGranted: coordinator.permissions.accessibility,
                    actionTitle: "Grant Access"
                ) {
                    coordinator.requestAccessibilityPermission()
                }

                HStack(spacing: 8) {
                    if !coordinator.permissions.accessibility {
                        Text("Already enabled in System Settings? Click Relaunch so macOS reloads permissions.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FlowTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    if !coordinator.permissions.allGranted {
                        Button("Relaunch App") {
                            coordinator.relaunchApplication()
                        }
                        .buttonStyle(SubtleOutlineButtonStyle(compact: true))
                    }

                    Button("Refresh Status") {
                        coordinator.refreshPermissionsAndDevices()
                    }
                    .buttonStyle(SubtleOutlineButtonStyle(compact: true))
                }
            }
        }
    }

    private func permissionRow(
        title: String,
        description: String,
        isGranted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(isGranted ? FlowTheme.readyGreen : FlowTheme.warningAmber)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
            }

            Spacer()

            if isGranted {
                Text("Granted")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(FlowTheme.readyGreen)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(FlowTheme.readyGreen.opacity(0.11))
                    )
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(DarkPrimaryButtonStyle(compact: true))
            }
        }
    }

    // MARK: - Local Storage

    private var localStorageSection: some View {
        settingsCard(title: "Local Storage", subtitle: "Settings and dictation history are stored on this Mac.") {
            HStack {
                Text(coordinator.store.baseDirectory.path)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button("Show in Finder") {
                    NSWorkspace.shared.open(coordinator.store.baseDirectory)
                }
                .buttonStyle(SubtleOutlineButtonStyle(compact: true))
            }
        }
    }

    // MARK: - Helper Card Wrapper

    private func settingsCard<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(FlowTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
            }

            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(FlowTheme.warmCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(FlowTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Actions

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            launchAtLoginError = "Move Sada.app to /Applications to enable Launch at Login."
        }
    }
}

private struct ProviderEditorTarget: Identifiable {
    let id = UUID()
    let provider: ProviderConfig?
}

private struct ProviderModelSelection: Hashable {
    let providerID: UUID
    let model: String
}
