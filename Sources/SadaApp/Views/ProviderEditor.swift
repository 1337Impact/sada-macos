import SwiftUI

#if canImport(SadaCore)
    import SadaCore
#endif

private enum ProviderPreset: String, CaseIterable, Identifiable {
    case google = "Google AI Studio"
    case openAI = "OpenAI"
    case groq = "Groq"
    case custom = "Custom"

    var id: Self { self }

    var baseURL: String {
        switch self {
        case .google: GeminiClient.defaultBaseURL.absoluteString
        case .openAI: "https://api.openai.com/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .custom: ""
        }
    }

    var models: [String] {
        switch self {
        case .google: GeminiModelCatalog.presetModelIDs
        case .openAI: ["gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"]
        case .groq: ["whisper-large-v3-turbo", "whisper-large-v3"]
        case .custom: []
        }
    }

    var keyURL: URL? {
        switch self {
        case .google: URL(string: "https://aistudio.google.com/apikey")
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .groq: URL(string: "https://console.groq.com/keys")
        case .custom: nil
        }
    }
}

extension ProviderFormat {
    var displayName: String {
        switch self {
        case .gemini: "Gemini audio"
        case .transcription: "Audio transcriptions"
        case .chat: "Audio chat completions"
        case .realtime: "OpenAI Realtime · 24 kHz"
        case .realtime16k: "Realtime · 16 kHz (self-hosted)"
        }
    }

    var capabilityDescription: String {
        switch self {
        case .gemini, .chat:
            "Supports dictation styles and dictionary hints."
        case .realtime, .realtime16k:
            "Streams audio as you speak. Live captions appear in Sada. Auto-paste inserts the final transcript once on stop. Cleanup styles are unavailable."
        case .transcription:
            "Uses direct transcription. Dictionary hints depend on the model. Cleanup styles are unavailable."
        }
    }
}

@MainActor
struct ProviderEditor: View {
    let coordinator: DictationCoordinator
    let provider: ProviderConfig?

    @Environment(\.dismiss) private var dismiss
    @State private var preset: ProviderPreset
    @State private var name: String
    @State private var baseURL: String
    @State private var key = ""
    @State private var modelIDs: String
    @State private var price: String
    @State private var warmupEnabled: Bool
    @State private var warmupPath: String
    @State private var formatOverride: ProviderFormat?
    @State private var discoveredModels: [String] = []
    @State private var isDiscovering = false
    @State private var status: String?
    @State private var error: String?

    init(coordinator: DictationCoordinator, provider: ProviderConfig?) {
        self.coordinator = coordinator
        self.provider = provider
        let initialPreset =
            provider.map { saved in
                ProviderPreset.allCases.first { $0.baseURL == saved.baseURL } ?? .custom
            } ?? .custom
        _preset = State(initialValue: initialPreset)
        _name = State(initialValue: provider?.name ?? "")
        _baseURL = State(initialValue: provider?.baseURL ?? initialPreset.baseURL)
        _modelIDs = State(initialValue: (provider?.models ?? initialPreset.models).joined(separator: ", "))
        _warmupEnabled = State(initialValue: provider?.warmupPath != nil)
        _warmupPath = State(initialValue: provider?.warmupPath ?? "/warmup")
        _price = State(initialValue: provider?.pricePerMinute.map { String($0) } ?? "")
        _formatOverride = State(initialValue: provider?.format)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(provider == nil ? "Add Provider" : "Edit Provider")
                .font(.system(size: 20, weight: .semibold))

            VStack(alignment: .leading, spacing: 10) {
                Picker("Provider", selection: $preset) {
                    ForEach(ProviderPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .onChange(of: preset) { _, value in applyPreset(value) }

                LabeledContent("Name") {
                    TextField("Optional · defaults to host", text: $name)
                        .labelsHidden()
                }
                if preset == .custom {
                    LabeledContent("Base URL") {
                        TextField("Base URL", text: $baseURL, prompt: Text("https://api.example.com/v1"))
                            .accessibilityIdentifier("provider-url")
                            .labelsHidden()
                    }
                } else {
                    Text(baseURL)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .textSelection(.enabled)
                }

                LabeledContent("API Key") {
                    SecureField(keyPlaceholder, text: $key)
                        .accessibilityLabel("API Key")
                        .accessibilityIdentifier("provider-key")
                }
                if let keyURL = preset.keyURL {
                    Link("Get an API key", destination: keyURL)
                        .font(.system(size: 12))
                }

                if preset == .custom || preset == .openAI {
                    Picker("API Format", selection: $formatOverride) {
                        Text("Automatic · \(inferredFormat.displayName)").tag(Optional<ProviderFormat>.none)
                        Text(ProviderFormat.transcription.displayName).tag(Optional(ProviderFormat.transcription))
                        Text(ProviderFormat.chat.displayName).tag(Optional(ProviderFormat.chat))
                        Text(ProviderFormat.realtime.displayName).tag(Optional(ProviderFormat.realtime))
                        if preset == .custom {
                            Text(ProviderFormat.realtime16k.displayName).tag(Optional(ProviderFormat.realtime16k))
                            Text(ProviderFormat.gemini.displayName).tag(Optional(ProviderFormat.gemini))
                        }
                    }
                }
                Text(format.capabilityDescription)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                LabeledContent("Model IDs") {
                    HStack {
                        TextField(
                            "Model IDs", text: $modelIDs, prompt: Text("Separate IDs with commas"), axis: .vertical
                        )
                        .lineLimit(1...3)
                        Button {
                            discoverModels()
                        } label: {
                            if isDiscovering {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Connect")
                            }
                        }
                        .accessibilityIdentifier("connect-provider")
                        .disabled(isDiscovering || !canConnect)
                    }
                }

                if discoveredModels.contains(where: { !models.contains($0) }) {
                    Menu("Add a discovered model") {
                        ForEach(discoveredModels, id: \.self) { model in
                            Button(model) {
                                modelIDs = (models + [model]).joined(separator: ", ")
                            }
                            .disabled(models.contains(model))
                        }
                    }
                }
                LabeledContent("USD per audio minute") {
                    TextField("Optional, overrides list prices", text: $price)
                }
                if !format.isRealtime {
                    Toggle("Warm up model when recording starts", isOn: $warmupEnabled)
                        .accessibilityIdentifier("provider-warmup")
                    if warmupEnabled {
                        LabeledContent("Warmup path") {
                            TextField("/warmup", text: $warmupPath)
                                .accessibilityIdentifier("provider-warmup-path")
                        }
                        Text(
                            "Sends a POST to this path on the provider’s host with the active model and API key. No audio is sent."
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(FlowTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(isDiscovering)

            if let error {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.warningAmber)
            } else if let status {
                Text(status)
                    .font(.system(size: 12))
                    .foregroundStyle(FlowTheme.textSecondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .accessibilityIdentifier("save-provider")
                    .keyboardShortcut(.defaultAction)
                    .disabled(isDiscovering || !canConnect || models.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: endpoint) { _, _ in clearDiscovery() }
        .onChange(of: key) { _, _ in clearDiscovery() }
        .onChange(of: formatOverride) { _, _ in
            clearDiscovery()
            if preset == .openAI {
                if format == .realtime && (models.isEmpty || models == preset.models) {
                    modelIDs = "gpt-live-transcribe"
                } else if format == .transcription && models == ["gpt-live-transcribe"] {
                    modelIDs = preset.models.joined(separator: ", ")
                } else if format == .chat && models == preset.models {
                    modelIDs = ""
                }
            }
        }
    }

    private var endpoint: String { trimmed(baseURL) }

    private var models: [String] {
        var seen: Set<String> = []
        return modelIDs.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",")))
            .map(trimmed)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private var inferredFormat: ProviderFormat {
        let host = URL(string: endpoint)?.host?.lowercased()
        if preset == .google || host == "generativelanguage.googleapis.com" { return .gemini }
        if preset == .groq || host == "api.groq.com" { return .transcription }
        let model = models.first?.lowercased() ?? ""
        if model.contains("whisper") || model.contains("transcri") { return .transcription }
        if model.contains("audio") || model.contains("omni") { return .chat }
        return .transcription
    }

    private var format: ProviderFormat {
        switch preset {
        case .google, .groq: inferredFormat
        case .openAI, .custom: formatOverride ?? inferredFormat
        }
    }

    private var keepsStoredKey: Bool {
        guard let provider else { return false }
        return provider.baseURL == endpoint && coordinator.store.hasProviderKey(provider.id)
    }

    private var requiresKey: Bool {
        let host = URL(string: endpoint)?.host?.lowercased()
        return format == .gemini || (host != nil && !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host ?? ""))
    }

    private var keyPlaceholder: String {
        if keepsStoredKey { return "API key (leave blank to keep saved key)" }
        return requiresKey ? "API key" : "API key (optional for local servers)"
    }

    private var canConnect: Bool {
        !endpoint.isEmpty && (!requiresKey || keepsStoredKey || !trimmed(key).isEmpty)
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func applyPreset(_ value: ProviderPreset) {
        name = value == .custom ? "" : value.rawValue
        baseURL = value.baseURL
        key = ""
        modelIDs = value.models.joined(separator: ", ")
        price = ""
        warmupEnabled = false
        warmupPath = "/warmup"
        formatOverride = nil
        clearDiscovery()
    }

    private func clearDiscovery() {
        discoveredModels = []
        status = nil
        error = nil
    }

    private func config(price: Double? = nil) -> ProviderConfig {
        ProviderConfig(
            id: provider?.id ?? UUID(),
            name: trimmed(name).isEmpty ? (URL(string: endpoint)?.host ?? "") : trimmed(name), baseURL: endpoint,
            format: format, models: models, pricePerMinute: price,
            warmupPath: warmupEnabled ? trimmed(warmupPath) : nil)
    }

    private func discoverModels() {
        clearDiscovery()
        isDiscovering = true
        var draft = config()
        let credential = key
        Task {
            defer { isDiscovering = false }
            do {
                var ids = try await coordinator.discover(provider: draft, key: credential)
                if ids.isEmpty && formatOverride == nil && draft.format == .transcription && models.isEmpty {
                    draft.format = .chat
                    ids = try await coordinator.discover(provider: draft, key: credential)
                }
                discoveredModels = Array(Set(ids)).sorted()
                if discoveredModels.isEmpty {
                    status = "Connected. No matching models found. Enter a model ID manually."
                } else {
                    if models.isEmpty || (provider == nil && models == preset.models) {
                        let preferred = preset.models.filter { discoveredModels.contains($0) }
                        modelIDs = (preferred.isEmpty ? discoveredModels : preferred).joined(separator: ", ")
                    }
                    status =
                        "Connected. Review the suggested IDs and save. Audio support is checked on first dictation."
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        let priceText = trimmed(price)
        let amount = Double(priceText)
        if !priceText.isEmpty && (amount.map { !$0.isFinite || $0 < 0 } ?? true) {
            error = "Enter a nonnegative price in USD per audio minute."
            return
        }
        do {
            try coordinator.saveProvider(config(price: amount), key: key)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
