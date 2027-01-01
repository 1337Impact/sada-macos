import Foundation
import SadaCore

/// Live smoke test exercising the real `GeminiClient` against every curated model
/// using a real 16 kHz mono WAV spoken clip synthesized via macOS `say`.
@main
struct SadaSmokeTestMain {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let apiKey = (env["SADA_TEST_API_KEY"] ?? env["GEMINI_API_KEY"] ?? LocalStore().loadAPIKey())
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !apiKey.isEmpty else {
            fputs("ERROR: No API key found. Set SADA_TEST_API_KEY or save a key in Sada Settings.\n", stderr)
            exit(1)
        }

        // Synthesize a real 16 kHz mono 16-bit PCM WAV clip via macOS `say`
        let tmpWav = FileManager.default.temporaryDirectory
            .appendingPathComponent("sada-smoke-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tmpWav) }

        let sayProc = Process()
        sayProc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sayProc.arguments = [
            "-o", tmpWav.path,
            "--data-format=LEI16@16000",
            "Testing Sada speech transcription on macOS.",
        ]
        do {
            try sayProc.run()
            sayProc.waitUntilExit()
        } catch {
            fputs("ERROR: Failed to run macOS `say`: \(error)\n", stderr)
            exit(1)
        }

        guard sayProc.terminationStatus == 0,
            let rawWav = try? Data(contentsOf: tmpWav),
            rawWav.count > 44
        else {
            fputs("ERROR: Failed to generate test WAV via `say`.\n", stderr)
            exit(1)
        }

        let pcm = AudioRecorder.extractPCMData(fromWAV: rawWav)
        let wavData = WAVEncoder.encodePCM16ToWAV(pcmData: pcm)
        let duration = WAVEncoder.durationSeconds(pcmByteCount: pcm.count)

        print(String(format: "Generated speech WAV: %.2fs (%d bytes)\n", duration, wavData.count))
        print("Running live Gemini AI Studio smoke test across \(GeminiModelCatalog.curatedModels.count) models...\n")

        let client = GeminiClient()
        var failures = 0

        for spec in GeminiModelCatalog.curatedModels {
            do {
                let res = try await client.transcribeAudio(
                    wavData: wavData,
                    durationSeconds: duration,
                    apiKey: apiKey,
                    modelSpec: spec,
                    style: .clean,
                    customDictionary: ["Sada", "macOS"]
                )
                let ok = !res.text.isEmpty
                if !ok { failures += 1 }
                let status = ok ? "PASS" : "EMPTY"
                print("[\(status)] \(spec.id)")
                print(
                    "       latency=\(res.latencyMs)ms | tokens(text=\(res.textInputTokens), audio=\(res.audioInputTokens), out=\(res.outputTokens), thought=\(res.thoughtTokens)) | cost=\(PriceCatalog.builtIn["gemini/" + spec.id]?.cost(usage: res.usage, seconds: duration).map(FlowFormatters.currency) ?? "unknown")"
                )
                print("       transcript: \"\(res.text)\"\n")
            } catch {
                failures += 1
                print("[FAIL] \(spec.id) -> \(error.localizedDescription)\n")
            }
        }

        if failures > 0 {
            fputs("Live smoke test finished with \(failures) failure(s).\n", stderr)
            exit(1)
        } else {
            print("All \(GeminiModelCatalog.curatedModels.count) Gemini models passed live transcription!")
        }
    }
}
