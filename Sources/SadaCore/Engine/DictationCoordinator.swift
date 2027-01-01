import AppKit
import Combine
import Foundation

/// Central @MainActor coordinator orchestrating push-to-talk hotkey detection, microphone recording,
/// provider transcription, text auto-injection, usage/cost tracking, and local persistence.
@MainActor
public final class DictationCoordinator: ObservableObject {
    public static let minimumRecordingDuration: Double = 0.28
    public static let silenceRMSThreshold: Float = 0.0015
    private static let waveformBarCount = 18

    // MARK: - Published State

    @Published public private(set) var history: [TranscriptEntry] = []
    @Published public private(set) var stats: UsageStats = .empty
    @Published public var settings: AppSettings {
        didSet {
            if settings != oldValue {
                persistSettings()
            }
        }
    }
    @Published private var providerState = ProviderState()
    private var providerLoadError: Error?
    @Published public private(set) var phase: DictationPhase = .idle
    @Published public private(set) var audioLevel: Float = 0
    @Published public private(set) var waveformBars: [Float] = Array(repeating: 0.08, count: 18)
    @Published public private(set) var permissions: PermissionSnapshot = PermissionsManager.currentSnapshot()
    @Published public private(set) var inputDevices: [AudioInputDevice] = []
    @Published public private(set) var activeRecordingSeconds: Double = 0
    @Published public private(set) var isManualRecording: Bool = false
    @Published public private(set) var lastErrorMessage: String?
    /// When the online price list was last fetched, if ever.
    @Published public private(set) var pricesUpdatedAt: Date?
    @Published public private(set) var priceUpdateError: String?
    @Published public private(set) var isUpdatingPrices = false
    /// Failed dictations currently being transcribed again.
    @Published public private(set) var retryingEntryIDs: Set<UUID> = []

    // MARK: - Dependencies

    public let store: LocalStore
    public let prices: PriceCatalog
    let client: ProviderClient
    public let textInjector: TextInjector
    private let outputMute: any RecordingOutputMuting
    private let audioRecorder: any AudioRecording
    private let hotkeyMonitor: GlobalHotkeyMonitor
    private let permissionProvider: @Sendable () -> PermissionSnapshot

    private var recordingTargetAppName: String?
    private var recordingStartedAt: Date?
    private var recordingDurationTimer: Timer?
    private var permissionPollTimer: Timer?
    private var hudDismissTask: Task<Void, Never>?
    @Published public private(set) var liveTranscript = ""
    private var streamID: UUID?
    private var streamInput: AsyncStream<Data>.Continuation?
    private var streamResult: Task<RealtimeResult, Error>?
    private var warmupTask: Task<Void, Never>?
    private var activeTranscriptionTask: Task<Void, Never>?

    public var isReadyForDictation: Bool {
        hasActiveModel && permissions.microphone.isGranted
    }

    public var providers: [ProviderConfig] { providerState.providers }
    public var activeModel: String { providerState.activeModel }
    public var activeProvider: ProviderConfig? {
        providers.first { $0.id == providerState.activeID && $0.models.contains(activeModel) }
    }
    public var hasActiveModel: Bool { activeProvider != nil }
    public var activeModelLabel: String {
        guard let provider = activeProvider else { return "No model selected" }
        return "\(provider.name) · \(activeModel)"
    }

    private func configurationError(_ message: String) -> NSError {
        NSError(domain: "Sada.Providers", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func checkEditable() throws {
        if let providerLoadError { throw providerLoadError }
        switch phase {
        case .recording, .transcribing:
            throw configurationError("Finish dictation before changing providers.")
        default: break
        }
    }

    func credential(for provider: ProviderConfig) async throws -> String {
        try Task.checkCancellation()
        guard providers.contains(where: { $0.id == provider.id && $0.baseURL == provider.baseURL }) else {
            throw configurationError("Provider has changed. Reopen Settings.")
        }
        return try store.providerKey(provider.id)
    }

    public func discover(provider: ProviderConfig, key: String) async throws -> [String] {
        var input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty, providers.contains(where: { $0.id == provider.id && $0.baseURL == provider.baseURL }) {
            input = try await credential(for: provider)
        }
        return try await client.discover(provider: provider, key: input)
    }

    private func commit(_ state: ProviderState) throws {
        try store.saveProviders(state)
        providerState = state
    }

    public func select(provider: ProviderConfig, model: String) throws {
        try checkEditable()
        guard providers.contains(provider), provider.models.contains(model) else {
            throw configurationError("Select a saved provider and model.")
        }
        var next = providerState
        next.activeID = provider.id
        next.activeModel = model
        try commit(next)
        lastErrorMessage = nil
    }

    public func saveProvider(_ provider: ProviderConfig, key: String) throws {
        try checkEditable()
        guard let first = provider.models.first, !provider.name.isEmpty,
            provider.models.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
            Set(provider.models).count == provider.models.count,
            provider.pricePerMinute.map({ $0 >= 0 && $0.isFinite }) ?? true
        else {
            throw configurationError("Check the provider name, model IDs and price.")
        }
        let previous = providers.first { $0.id == provider.id }
        let input = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let keepKey = previous?.baseURL == provider.baseURL && input.isEmpty && store.hasProviderKey(provider.id)
        try ProviderClient.validateConfiguration(provider: provider, newKey: keepKey ? nil : input)
        var next = providerState
        var saved = provider
        // Keep the old endpoint and credential paired even if the app exits mid-save.
        if let previous, previous.baseURL != provider.baseURL {
            saved = ProviderConfig(
                name: provider.name, baseURL: provider.baseURL,
                format: provider.format, models: provider.models,
                pricePerMinute: provider.pricePerMinute, warmupPath: provider.warmupPath)
        }
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            next.providers[index] = saved
        } else {
            next.providers.append(saved)
        }
        if providers.isEmpty || next.activeID == provider.id {
            next.activeID = saved.id
            if !saved.models.contains(activeModel) { next.activeModel = first }
        }
        // Persist metadata first. If the local key write fails, restore metadata
        // without having to read or copy the previous secret for rollback.
        try store.saveProviders(next)
        do {
            if !input.isEmpty { try store.saveProviderKey(input, id: saved.id) }
            if saved.id != provider.id { try store.saveProviderKey("", id: provider.id) }
        } catch {
            if saved.id != provider.id && !input.isEmpty { try? store.saveProviderKey("", id: saved.id) }
            try store.saveProviders(providerState)
            throw error
        }
        providerState = next
        lastErrorMessage = nil
    }

    public func removeProvider(_ provider: ProviderConfig) throws {
        try checkEditable()
        guard providers.contains(provider) else { return }
        var next = providerState
        next.providers.removeAll { $0.id == provider.id }
        if next.activeID == provider.id {
            next.activeID = nil
            next.activeModel = ""
        }
        try store.saveProviders(next)
        do { try store.saveProviderKey("", id: provider.id) } catch {
            try store.saveProviders(providerState)
            throw error
        }
        providerState = next
    }

    public init(
        store: LocalStore = LocalStore(),
        geminiClient: GeminiClient = GeminiClient(),
        providerSession: URLSession = .shared,
        prices: PriceCatalog? = nil,
        audioRecorder: any AudioRecording = AudioRecorder(),
        outputMute: (any RecordingOutputMuting)? = nil,
        textInjector: TextInjector? = nil,
        hotkeyMonitor: GlobalHotkeyMonitor? = nil,
        permissionProvider: (@Sendable () -> PermissionSnapshot)? = nil,
        startMonitoringImmediately: Bool = true
    ) {
        self.store = store
        self.prices = prices ?? PriceCatalog(cacheURL: store.baseDirectory.appendingPathComponent("prices.json"))
        self.client = ProviderClient(gemini: geminiClient, session: providerSession)
        self.audioRecorder = audioRecorder
        self.outputMute = outputMute ?? RecordingMute()
        self.textInjector = textInjector ?? TextInjector()
        self.hotkeyMonitor = hotkeyMonitor ?? GlobalHotkeyMonitor()
        self.permissionProvider = permissionProvider ?? { PermissionsManager.currentSnapshot() }

        self.settings = store.loadSettings()
        do { providerState = try store.loadProviders() } catch {
            providerLoadError = error
            lastErrorMessage = error.localizedDescription
        }
        self.history = store.loadHistory()
        store.pruneFailedAudio(keeping: Set(self.history.filter(\.isFailed).map(\.id)))
        self.stats = UsageStats.compute(from: self.history)
        self.permissions = self.permissionProvider()
        self.inputDevices = AudioRecorder.availableInputDevices()
        self.pricesUpdatedAt = self.prices.updatedAt

        wireAudioRecorder()
        wireHotkeyMonitor()

        if startMonitoringImmediately {
            self.hotkeyMonitor.start()
            self.updatePermissionPolling()
            if settings.updatePricesOnline { updatePrices() }
        }
    }

    // MARK: - Pricing

    /// The price Sada uses for the active model, or nil when it is unknown.
    public var activePrice: ResolvedPrice? {
        activeProvider.flatMap { prices.price(for: activeModel, provider: $0) }
    }

    /// Fetches the online price list in the background when it is older than a day, or always with `force`.
    public func updatePrices(force: Bool = false) {
        guard !isUpdatingPrices, force || prices.needsRefresh else { return }
        isUpdatingPrices = true
        let prices = self.prices
        let session = client.session
        Task { [weak self] in
            var failure: String?
            do { try await prices.refresh(session: session, force: force) } catch {
                failure = "Couldn't update prices. Using the last saved prices."
            }
            guard let self else { return }
            self.isUpdatingPrices = false
            self.priceUpdateError = failure
            self.pricesUpdatedAt = prices.updatedAt
        }
    }

    // MARK: - Lifecycle & Permissions

    public func refreshPermissionsAndDevices() {
        let previousAccessibility = permissions.accessibility
        let latest = permissionProvider()
        permissions = latest
        inputDevices = AudioRecorder.availableInputDevices()

        // Re-register global NSEvent monitors immediately when Accessibility flips ON
        if !previousAccessibility && latest.accessibility {
            hotkeyMonitor.stop()
            hotkeyMonitor.start()
        }
        updatePermissionPolling()
    }

    public func relaunchApplication() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    public func requestMicrophonePermission() async {
        _ = await PermissionsManager.requestMicrophoneAccess()
        permissions = PermissionsManager.currentSnapshot()
    }

    public func requestAccessibilityPermission() {
        PermissionsManager.promptForAccessibility()
        PermissionsManager.openAccessibilitySettings()
        permissions = PermissionsManager.currentSnapshot()
    }

    public func stopMonitoring() {
        hotkeyMonitor.stop()
        warmupTask?.cancel()
        discardStream()
        audioRecorder.cancel()
        outputMute.end()
        stopDurationTimer()
        permissionPollTimer?.invalidate()
        permissionPollTimer = nil
    }

    private func updatePermissionPolling() {
        if permissions.allGranted {
            permissionPollTimer?.invalidate()
            permissionPollTimer = nil
            return
        }
        guard permissionPollTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previousAccessibility = self.permissions.accessibility
                let latest = PermissionsManager.currentSnapshot()
                if latest != self.permissions {
                    self.permissions = latest
                    if !previousAccessibility && latest.accessibility {
                        self.hotkeyMonitor.stop()
                        self.hotkeyMonitor.start()
                    }
                }
                if latest.allGranted {
                    self.permissionPollTimer?.invalidate()
                    self.permissionPollTimer = nil
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionPollTimer = timer
    }

    // MARK: - Manual Start / Stop (UI Button)

    public func toggleManualRecording() {
        switch phase {
        case .recording:
            finishRecording()
        case .transcribing:
            break
        default:
            isManualRecording = true
            beginRecording()
        }
    }

    public func cancelCurrentRecording() {
        guard case .recording = phase else { return }
        warmupTask?.cancel()
        discardStream()
        audioRecorder.cancel()
        outputMute.end()
        hotkeyMonitor.forceReset()
        stopDurationTimer()
        isManualRecording = false
        resetWaveform()
        phase = .idle
    }

    // MARK: - History & Dictionary Management

    public func copyEntry(_ entry: TranscriptEntry) {
        guard !entry.isFailed else { return }
        textInjector.copyOnly(entry.text)
    }

    public func copyLastTranscript() -> Bool {
        guard let latest = history.first(where: { !$0.isFailed }) else { return false }
        textInjector.copyOnly(latest.text)
        return true
    }

    public func deleteEntry(_ entry: TranscriptEntry) {
        history.removeAll { $0.id == entry.id }
        store.removeFailedAudio(id: entry.id)
        recomputeAndSaveHistory()
    }

    public func clearAllHistory() {
        history.removeAll()
        store.pruneFailedAudio(keeping: [])
        recomputeAndSaveHistory()
    }

    /// Transcribes a failed dictation's saved recording again with the model selected in Settings.
    /// On success the entry becomes a normal dictation and its text is copied to the clipboard.
    public func retryEntry(_ entry: TranscriptEntry) {
        guard entry.isFailed, !retryingEntryIDs.contains(entry.id) else { return }
        guard let wav = store.loadFailedAudio(id: entry.id) else {
            replaceFailed(
                entry, reason: "The recording for this dictation is no longer available.",
                modelId: entry.modelId, providerName: entry.providerName)
            return
        }
        guard let provider = activeProvider else {
            replaceFailed(
                entry, reason: "Choose a transcription model in Settings.",
                modelId: entry.modelId, providerName: entry.providerName)
            return
        }
        let model = activeModel
        let style = settings.dictationStyle
        let dictionary = settings.customDictionary
        retryingEntryIDs.insert(entry.id)
        store.appendLog("Retrying failed dictation (model=\(model), attempt=\((entry.retryCount ?? 0) + 1))")
        Task { [weak self] in
            guard let self else { return }
            defer { self.retryingEntryIDs.remove(entry.id) }
            do {
                let (response, cost) = try await self.transcribe(
                    provider: provider, model: model, wav: wav, durationSeconds: entry.audioDurationSeconds,
                    style: style, dictionary: dictionary, pending: nil, startedAt: Date())
                let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.replaceFailed(
                        entry, reason: "No speech detected.", modelId: model, providerName: provider.name)
                    return
                }
                let success = self.makeEntry(
                    response: response, text: text, cost: cost, provider: provider,
                    durationSeconds: entry.audioDurationSeconds,
                    targetApp: entry.targetAppName, style: style,
                    id: entry.id, createdAt: entry.createdAt)
                guard let index = self.history.firstIndex(where: { $0.id == entry.id }) else { return }
                self.history[index] = success
                self.store.removeFailedAudio(id: entry.id)
                self.recomputeAndSaveHistory()
                self.textInjector.copyOnly(text)
                self.store.appendLog(
                    "Retry transcribed \(success.wordCount) words via \(success.modelId) (cost=\(success.costLabel))")
            } catch {
                self.replaceFailed(
                    entry, reason: error.localizedDescription, modelId: model, providerName: provider.name)
            }
        }
    }

    private func replaceFailed(_ entry: TranscriptEntry, reason: String, modelId: String, providerName: String?) {
        guard let index = history.firstIndex(where: { $0.id == entry.id }) else { return }
        history[index] = .failed(
            id: entry.id, createdAt: entry.createdAt, reason: reason,
            audioDurationSeconds: entry.audioDurationSeconds, modelId: modelId,
            providerName: providerName, targetAppName: entry.targetAppName,
            style: entry.style, retryCount: (entry.retryCount ?? 0) + 1)
        recomputeAndSaveHistory()
        store.appendLog("Retry failed: \(reason)")
    }

    /// Keeps a recording that could not be transcribed as a failed history entry the user can retry.
    private func saveFailure(
        reason: String, recorded: RecordedAudio, modelId: String, providerName: String?,
        targetApp: String?, style: DictationStyle
    ) {
        let entry = TranscriptEntry.failed(
            reason: reason, audioDurationSeconds: recorded.durationSeconds,
            modelId: modelId, providerName: providerName,
            targetAppName: targetApp, style: style)
        do { try store.saveFailedAudio(recorded.wavData, id: entry.id) } catch {
            store.appendLog("Could not keep failed recording: \(error.localizedDescription)")
        }
        history.insert(entry, at: 0)
        recomputeAndSaveHistory()
    }

    public func addDictionaryTerm(_ rawTerm: String) {
        let trimmed = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !settings.customDictionary.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            settings.customDictionary.append(trimmed)
        }
    }

    public func removeDictionaryTerm(_ term: String) {
        settings.customDictionary.removeAll { $0 == term }
    }

    public func dismissLastError() {
        lastErrorMessage = nil
    }

    // MARK: - Core Dictation Flow

    private func beginRecording() {
        // Don't start if already recording or transcribing
        switch phase {
        case .recording, .transcribing:
            return
        default:
            break
        }

        hudDismissTask?.cancel()
        hudDismissTask = nil

        guard hasActiveModel else {
            isManualRecording = false
            hotkeyMonitor.forceReset()
            showTransientError("Choose a transcription model in Settings.")
            return
        }

        let currentPerms = permissionProvider()
        permissions = currentPerms

        if currentPerms.microphone == .notDetermined {
            isManualRecording = false
            hotkeyMonitor.forceReset()
            Task { [weak self] in
                await self?.requestMicrophonePermission()
            }
            showTransientError("Grant Microphone access, then hold Control + Option again.")
            return
        }

        guard currentPerms.microphone.isGranted else {
            isManualRecording = false
            hotkeyMonitor.forceReset()
            showTransientError("Microphone access is off. Enable it in System Settings.")
            return
        }

        // Capture active frontmost app name for history context
        let frontApp = NSWorkspace.shared.frontmostApplication
        if frontApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            recordingTargetAppName = frontApp?.localizedName
        } else {
            recordingTargetAppName = "Sada"
        }

        if settings.muteBackgroundAudio { outputMute.begin() }
        do {
            if let provider = activeProvider, provider.usesRealtime(activeModel) {
                try beginStream(provider)
            } else {
                try audioRecorder.start(preferredDeviceUID: settings.preferredInputDeviceUID)
            }
        } catch {
            outputMute.end()
            isManualRecording = false
            hotkeyMonitor.forceReset()
            showTransientError(error.localizedDescription)
            return
        }

        let now = Date()
        lastErrorMessage = nil
        resetWaveform()
        phase = .recording(startedAt: now)
        startDurationTimer(from: now)
        if streamID == nil { startProviderWarmup() }
        store.appendLog("Recording started (model=\(activeModel), targetApp=\(recordingTargetAppName ?? "unknown"))")

        if settings.playSoundCues && !settings.muteBackgroundAudio {
            playSoundCue(named: "Tink", volume: 0.22)
        }
    }

    private func discardStream() {
        streamID = nil
        streamResult?.cancel()
        streamResult = nil
        streamInput?.finish()
        streamInput = nil
        liveTranscript = ""
    }

    private func beginStream(_ provider: ProviderConfig) throws {
        let id = UUID()
        let (audio, input) = AsyncStream<Data>.makeStream()
        let model = activeModel
        let dictionary = settings.customDictionary
        let realtime = RealtimeClient(session: client.session)
        // Capture immediately, retaining the initial frames during the WebSocket handshake.
        try audioRecorder.startStreaming(
            preferredDeviceUID: settings.preferredInputDeviceUID,
            sampleRate: provider.format == .realtime ? 24000 : 16000
        ) {
            input.yield($0)
        }
        streamID = id
        streamInput = input
        streamResult = Task { [weak self] in
            guard let self else { throw CancellationError() }
            do {
                let key = try await self.credential(for: provider)
                try Task.checkCancellation()
                return try await realtime.stream(
                    provider: provider, model: model, key: key,
                    dictionary: dictionary, chunks: audio
                ) { [weak self] text in
                    await self?.updatePreview(text, id: id)
                }
            } catch {
                // Keep recording: the audio is saved as a failed dictation when the user stops.
                if self.streamID == id, !(error is CancellationError) {
                    self.store.appendLog("Live session failed during recording: \(error.localizedDescription)")
                }
                throw error
            }
        }
    }

    private func updatePreview(_ text: String, id: UUID) {
        if streamID == id { liveTranscript = text }
    }

    private func startProviderWarmup() {
        warmupTask?.cancel()
        guard let provider = activeProvider, provider.warmupPath != nil else { return }
        warmupTask = Task { [weak self, model = activeModel] in
            guard let self else { return }
            do {
                let key = try await self.credential(for: provider)
                try Task.checkCancellation()
                try await self.client.warmUp(provider: provider, key: key, model: model)
            } catch {
                guard !Task.isCancelled else { return }
                self.store.appendLog("Provider warmup failed. Continuing dictation.")
            }
        }
    }

    private func finishRecording() {
        guard case .recording = phase else { return }

        stopDurationTimer()
        isManualRecording = false
        let targetApp = recordingTargetAppName
        recordingTargetAppName = nil

        var submitted = false
        defer { if !submitted { discardStream() } }
        let capture = audioRecorder.stop()
        outputMute.end()
        guard let recorded = capture else {
            resetWaveform()
            store.appendLog("Recording stopped with no audio buffers captured.")
            showTransientError("No audio captured from microphone. Check input device in Settings.")
            return
        }

        resetWaveform()
        store.appendLog(
            String(
                format: "Recording stopped: duration=%.2fs peakRMS=%.4f wavBytes=%d", recorded.durationSeconds,
                recorded.peakRMS, recorded.wavData.count))

        // Skip accidental taps / ultra-short holds without spending API credits
        if recorded.durationSeconds < Self.minimumRecordingDuration {
            store.appendLog("Skipped short recording (< \(Self.minimumRecordingDuration)s)")
            phase = .idle
            return
        }

        // Skip pure silence / muted mic without uploading audio
        if recorded.peakRMS < Self.silenceRMSThreshold {
            store.appendLog("Skipped silent recording (peakRMS=\(recorded.peakRMS))")
            showTransientError("No speech detected.")
            return
        }

        if settings.playSoundCues {
            playSoundCue(named: "Pop", volume: 0.22)
        }

        phase = .transcribing(durationSeconds: recorded.durationSeconds)

        let model = activeModel
        let style = settings.dictationStyle
        guard let provider = activeProvider else {
            saveFailure(
                reason: "Choose a transcription model in Settings.", recorded: recorded, modelId: model,
                providerName: nil, targetApp: targetApp, style: style)
            showTransientError("Choose a transcription model in Settings.")
            return
        }
        let dictionary = settings.customDictionary
        let autoPaste = settings.autoPasteEnabled
        let restoreClipboard = settings.restoreClipboardAfterPaste
        let playSounds = settings.playSoundCues

        submitted = true
        let pending = streamResult
        let stopped = Date()
        streamInput?.finish()
        activeTranscriptionTask?.cancel()
        activeTranscriptionTask = Task { [weak self] in
            guard let self else { return }
            defer { self.discardStream() }
            do {
                let (response, cost) = try await self.transcribe(
                    provider: provider, model: model, wav: recorded.wavData,
                    durationSeconds: recorded.durationSeconds, style: style, dictionary: dictionary,
                    pending: pending, startedAt: stopped)

                guard !Task.isCancelled else { return }

                let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.showTransientError("No speech detected.")
                    return
                }

                let entry = self.makeEntry(
                    response: response, text: text, cost: cost, provider: provider,
                    durationSeconds: recorded.durationSeconds, targetApp: targetApp, style: style)
                self.history.insert(entry, at: 0)
                self.recomputeAndSaveHistory()
                self.lastErrorMessage = nil
                self.store.appendLog(
                    "Transcribed \(entry.wordCount) words in \(entry.latencyMs)ms via \(entry.modelId) (cost=\(entry.costLabel))"
                )

                let outcome = await self.textInjector.inject(
                    text: text,
                    autoPaste: autoPaste,
                    restoreClipboard: restoreClipboard
                )

                if playSounds {
                    self.playSoundCue(named: "Glass", volume: 0.16)
                }

                self.phase = .completed(preview: text, autoPasted: outcome.pastedAutomatically)
                self.scheduleHUDReset(afterSeconds: 1.35)
            } catch {
                guard !Task.isCancelled else { return }
                self.store.appendLog("Transcription failed: \(error.localizedDescription)")
                self.saveFailure(
                    reason: error.localizedDescription, recorded: recorded, modelId: model,
                    providerName: provider.name, targetApp: targetApp, style: style)
                self.showTransientError(error.localizedDescription)
            }
        }
    }

    // MARK: - Wiring & Helpers

    private func wireAudioRecorder() {
        audioRecorder.onAudioLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.phase else { return }
                self.audioLevel = level
                var next = self.waveformBars
                if !next.isEmpty {
                    next.removeFirst()
                }
                next.append(max(0.08, min(1.0, level)))
                self.waveformBars = next
            }
        }

        audioRecorder.onCaptureFailure = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.phase else { return }
                self.cancelCurrentRecording()
                self.showTransientError(
                    "Microphone stopped sending audio. Reconnect it or choose another input in Settings.")
            }
        }

        audioRecorder.onMaxDurationReached = { [weak self] in
            Task { @MainActor [weak self] in
                self?.hotkeyMonitor.forceReset()
                self?.finishRecording()
            }
        }
    }

    private func wireHotkeyMonitor() {
        hotkeyMonitor.onStartRecording = { [weak self] in
            self?.isManualRecording = false
            self?.beginRecording()
        }
        hotkeyMonitor.onFinishRecording = { [weak self] in
            self?.finishRecording()
        }
        hotkeyMonitor.onCancelRecording = { [weak self] in
            self?.cancelCurrentRecording()
        }
    }

    func startDurationTimer(from startedAt: Date) {
        stopDurationTimer()
        recordingStartedAt = startedAt
        activeRecordingSeconds = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let started = self.recordingStartedAt else { return }
                self.activeRecordingSeconds = max(0, Date().timeIntervalSince(started))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        recordingDurationTimer = timer
    }

    func stopDurationTimer() {
        recordingDurationTimer?.invalidate()
        recordingDurationTimer = nil
        recordingStartedAt = nil
        activeRecordingSeconds = 0
    }

    private func resetWaveform() {
        audioLevel = 0
        waveformBars = Array(repeating: 0.08, count: Self.waveformBarCount)
    }

    private func showTransientError(_ message: String) {
        lastErrorMessage = message
        store.appendLog("Dictation failed")
        phase = .error(message: message)
        scheduleHUDReset(afterSeconds: 4.0)
    }

    private func scheduleHUDReset(afterSeconds seconds: Double) {
        hudDismissTask?.cancel()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            switch self.phase {
            case .completed, .error:
                self.phase = .idle
            default:
                break
            }
        }
    }

    private func recomputeAndSaveHistory() {
        stats = UsageStats.compute(from: history)
        try? store.saveHistory(history)
    }

    private func persistSettings() {
        try? store.saveSettings(settings)
    }

    private func playSoundCue(named name: String, volume: Float) {
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = volume
        sound.play()
    }
}
