import Foundation

/// Streams a WAV file to Mistral at speaking pace and compares the live transcript with an upload
/// of the same audio. Reads the key from MISTRAL_API_KEY and prints text and timings only.
@main
private enum LiveTranscriptionCheck {
    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var first: TimeInterval?
        private var updates = 0
        private var dropped = false
        var firstWords: TimeInterval? { lock.withLock { first } }
        var count: Int { lock.withLock { updates } }
        var lost: Bool { lock.withLock { dropped } }
        func note(_ update: LiveTranscriptionUpdate, at time: TimeInterval) {
            lock.withLock {
                if update == .lost { dropped = true; return }
                updates += 1
                if first == nil { first = time }
            }
        }
    }

    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count == 2, let wav = try? Data(contentsOf: URL(fileURLWithPath: arguments[1])),
              let data = wav.range(of: Data("data".utf8)) else { fail("Usage: live-transcription-check recording.wav") }
        guard let key = ProcessInfo.processInfo.environment["MISTRAL_API_KEY"], !key.isEmpty else {
            fail("Set MISTRAL_API_KEY to run this check. It sends synthetic speech to Mistral and costs under a cent.")
        }
        let pcm = wav.subdata(in: (data.upperBound + 4)..<wav.count)
        let clock = { ProcessInfo.processInfo.systemUptime }
        let began = clock(), progress = Progress()
        print(String(format: "Audio: %.1f s", Double(pcm.count) / 32_000))
        do {
            let live = MistralLiveTranscriber.configured().start(model: .voxtralRealtime, apiKey: key) {
                progress.note($0, at: clock() - began)
            }
            for start in stride(from: 0, to: pcm.count, by: 3_200) {
                live.append(pcm.subdata(in: start..<min(start + 3_200, pcm.count)))
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let stopped = clock()
            let text = try await live.finish()
            print(String(format: "Live:   first words at %.2f s, %d updates, finished %.2f s after the end",
                         progress.firstWords ?? -1, progress.count, clock() - stopped))
            print("        \(text)")
            let uploaded = clock()
            let upload = try await TranscriptionClient.configured()
                .transcribe(wav, model: ModelOption.voxtralRealtime.uploadModel, apiKey: key)
            print(String(format: "Upload: finished %.2f s after the end", clock() - uploaded))
            print("        \(upload)")
        } catch { fail("\(progress.lost ? "The live connection failed. " : "")\(error.localizedDescription)") }
    }

    private static func fail(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }
}
