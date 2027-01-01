import Foundation

extension DictationCoordinator {
    /// Transcribes a recording and prices it. `pending` is a live session that already received the
    /// audio; without one, realtime models replay the saved recording through a new session.
    func transcribe(
        provider: ProviderConfig, model: String, wav: Data, durationSeconds: Double,
        style: DictationStyle, dictionary: [String],
        pending: Task<RealtimeResult, Error>?, startedAt: Date
    ) async throws -> (TranscriptionResponse, Double?) {
        let response: TranscriptionResponse
        var formattingCost: Double?
        var liveUsage: TokenUsage?
        let session =
            pending
            ?? (provider.usesRealtime(model)
                ? replay(wav: wav, provider: provider, model: model, dictionary: dictionary) : nil)
        if let session {
            // Also bound time waiting for any queued frames on a stalled uplink.
            let timeout = Task {
                try await Task.sleep(for: .seconds(35))
                session.cancel()
            }
            defer { timeout.cancel() }
            let final = try await withTaskCancellationHandler {
                try await session.value
            } onCancel: {
                session.cancel()
            }
            var text = final.text
            var usage = final.usage
            liveUsage = final.usage
            // Live models return literal speech recognition, so Clean style needs a text formatting pass.
            if style == .clean, ProviderClient.canFormat(provider: provider, model: model),
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                do {
                    let key = try await credential(for: provider)
                    let formatted = try await client.format(
                        provider: provider, key: key, text: text,
                        customDictionary: dictionary)
                    if !formatted.text.isEmpty {
                        text = formatted.text
                        formattingCost = prices.price(for: formatted.modelId, provider: provider)?
                            .cost(usage: formatted.usage, seconds: 0)
                        usage.textInput += formatted.textInputTokens
                        usage.textOutput += formatted.outputTokens
                        usage.thoughts += formatted.thoughtTokens
                    }
                } catch {
                    try Task.checkCancellation()
                    store.appendLog("Formatting failed, pasting raw transcript: \(error.localizedDescription)")
                }
            }
            response = TranscriptionResponse(
                text: text, modelId: model,
                latencyMs: Int(Date().timeIntervalSince(startedAt) * 1000),
                textInputTokens: usage.textInput, audioInputTokens: usage.audioInput,
                outputTokens: usage.textOutput, thoughtTokens: usage.thoughts,
                audioOutputTokens: usage.audioOutput)
        } else {
            let key = try await credential(for: provider)
            response = try await client.transcribe(
                provider: provider, key: key, model: model,
                wavData: Self.wav(wav, rate: WAVEncoder.defaultSampleRate), durationSeconds: durationSeconds,
                style: style, customDictionary: dictionary
            )
        }
        // Price the Live session on its own tokens; the formatting pass is priced as its text model.
        let cost = prices.price(for: response.modelId, provider: provider)?
            .cost(usage: liveUsage ?? response.usage, seconds: durationSeconds)
            .map { $0 + (formattingCost ?? 0) }
        return (response, cost)
    }

    /// Streams a saved recording through a new realtime session at the rate the provider expects.
    private func replay(
        wav: Data, provider: ProviderConfig, model: String,
        dictionary: [String]
    ) -> Task<RealtimeResult, Error> {
        let rate = provider.format == .realtime ? 24000 : 16000
        let pcm = AudioRecorder.extractPCMData(fromWAV: Self.wav(wav, rate: rate))
        let (audio, input) = AsyncStream<Data>.makeStream()
        let chunkBytes = rate / 5 * 2  // 200 ms
        var offset = 0
        while offset < pcm.count {
            let end = min(pcm.count, offset + chunkBytes)
            input.yield(pcm.subdata(in: offset..<end))
            offset = end
        }
        input.finish()
        let realtime = RealtimeClient(session: client.session)
        return Task { [weak self] in
            guard let self else { throw CancellationError() }
            let key = try await self.credential(for: provider)
            try Task.checkCancellation()
            return try await realtime.stream(
                provider: provider, model: model, key: key,
                dictionary: dictionary, chunks: audio
            ) { _ in }
        }
    }

    /// The recording as WAV at `rate`, converting if it was captured at another rate.
    private static func wav(_ wav: Data, rate: Int) -> Data {
        guard let source = WAVEncoder.sampleRate(ofWAV: wav), source != rate else { return wav }
        let pcm = WAVEncoder.resamplePCM16(AudioRecorder.extractPCMData(fromWAV: wav), from: source, to: rate)
        return WAVEncoder.encodePCM16ToWAV(pcmData: pcm, sampleRate: rate)
    }

    func makeEntry(
        response: TranscriptionResponse, text: String, cost: Double?, provider: ProviderConfig,
        durationSeconds: Double, targetApp: String?, style: DictationStyle,
        id: UUID = UUID(), createdAt: Date = Date()
    ) -> TranscriptEntry {
        TranscriptEntry(
            id: id,
            createdAt: createdAt,
            text: text,
            audioDurationSeconds: durationSeconds,
            latencyMs: response.latencyMs,
            modelId: response.modelId,
            textInputTokens: response.textInputTokens,
            audioInputTokens: response.audioInputTokens,
            outputTokens: response.outputTokens + response.audioOutputTokens,
            thoughtTokens: response.thoughtTokens,
            estimatedCostUSD: cost ?? 0,
            providerName: provider.name,
            costUnavailable: cost == nil,
            targetAppName: targetApp,
            style: style
        )
    }
}
