# Using Sada

1. Open Sada and choose **Settings → Add Provider**.
2. Choose a preset or paste a custom API base URL such as `https://api.example.com/v1`. Enter the key. Compatible loopback servers such as `http://localhost:8000/v1` can run without a key.
3. Click **Connect** to list likely models. Review the suggested IDs and click **Save**. If listing is unavailable, choose the API format and enter comma-separated model IDs manually. Discovery does not upload audio. The first dictation tests audio support.
4. Choose **Active Model** to switch. The first saved provider becomes active automatically. Removing the active provider pauses dictation until you select another model.
5. Allow Microphone and Accessibility, then hold **Control + Option** while speaking and release to transcribe.

Audio and dictionary hints go to the selected endpoint. There is no automatic fallback to another provider. Direct speech-to-text models can ignore vocabulary hints and do not apply the cleanup prompt. Use audio chat or Gemini for instruction-based formatting. Save separate connections for different API formats or per-minute rates.

## Realtime transcription

For Google AI Studio, choose **gemini-transcribe-live-1** for rolling captions and one final paste, or **gemini-live-1** for conversational Live input transcription, under **Settings → Transcription Providers → Active Model**. Both use the saved Google key and stream 16 kHz microphone audio. Sada displays input transcription as Google supplies it, which may be after release. It ignores the assistant reply and pastes only your speech. The optional Clean pass runs after transcription.

For a self-hosted server that speaks the OpenAI Realtime transcription protocol with 16 kHz PCM, choose **Realtime · 16 kHz (self-hosted)** in **Settings → Transcription Providers → Edit → API Format**. Enter its base URL ending in `/v1` and its model ID. For OpenAI, choose **OpenAI Realtime · 24 kHz** and `gpt-live-transcribe`. Save and choose the provider in **Active Model**. Select **Audio transcriptions** to switch back to file uploads.

Realtime sends audio immediately over WebSocket, including speech before cancellation. Escape discards the local draft and closes the socket. The home screen and floating panel show provisional text. On release the app waits for the final transcript and uses the existing auto-paste or clipboard setting once. Pauses never trigger a paste. Realtime servers are expected to warm up when the socket opens, so separate HTTP warmup is skipped. Realtime latency measures the wait after stopping.

Gemini Live models return literal speech recognition, so with the **Clean** style Sada sends the final transcript to Gemini 3.5 Flash-Lite as text to remove stutters, repeated words and filler, and to add punctuation, paragraphs and lists. This adds a request and its tokens count toward the estimated cost. If formatting fails, the raw transcript is pasted. **Verbatim** skips this step.

## Cost estimates

Sada estimates each dictation's cost from the tokens the provider reports, split into text and audio, input and output, and thinking. Gemini Live models report usage too. Sada uses the first available price below.

1. **Your rate:** the provider's optional **USD per audio minute** in **Settings → Edit**.
2. **Online price list:** [LiteLLM's public model prices](https://github.com/BerriAI/litellm/blob/main/model_prices_and_context_window.json), fetched at most once a day and cached in `prices.json`. It covers Google AI Studio, OpenAI and Groq models.
3. **Built-in prices** for the Google AI Studio presets, used offline and before the first update.

Self-hosted and other endpoints show **Price unavailable** unless you enter a rate. Turn off **Update model prices online daily** in Settings to stop the download, which requests one public file from GitHub and sends no audio, text or keys. Prices are estimates; check your provider's bill for exact charges.

## Optional model warmup

In Settings, add or edit a provider and enable **Warm up model when recording starts**. The default path is `/warmup`. For a base URL of `https://server.example/v1`, Sada sends an authenticated `POST https://server.example/warmup?model=<active-model-id>` with no audio. Enter `/v1/warmup` if the server uses that path instead. The server should accept the same model IDs as transcription. Warmup runs in the background and never delays submission of a short recording.
