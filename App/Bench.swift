import AVFoundation
import Foundation
import Speech
import UIKit
import WhisperKit

struct BenchError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Engine: String, CaseIterable, Identifiable {
    case apple = "Apple SpeechAnalyzer"
    case whisperSmallEn = "WhisperKit small.en"
    case whisperTurbo = "WhisperKit large-v3-turbo"

    var id: String { rawValue }

    /// Folder name in huggingface.co/argmaxinc/whisperkit-coreml
    var whisperModel: String? {
        switch self {
        case .apple: return nil
        case .whisperSmallEn: return "openai_whisper-small.en"
        case .whisperTurbo: return "openai_whisper-large-v3-v20240930_turbo"
        }
    }
}

struct BenchResult: Identifiable {
    let id = UUID()
    let engine: Engine
    let audioSeconds: Double
    let loadSeconds: Double
    let transcribeSeconds: Double
    let words: Int
    let preview: String
    let thermal: String

    /// Seconds of audio transcribed per second of work ("10x real time").
    var speed: Double { audioSeconds / max(transcribeSeconds, 0.001) }
    /// Same metric podsum uses on the Mac mini (small.en there: 0.54).
    var rtf: Double { transcribeSeconds / audioSeconds }

    var summary: String {
        String(format: "%@: %.0f s audio in %.1f s → %.1f× real time (RTF %.3f), load %.1f s, %d words, thermal %@",
               engine.rawValue, audioSeconds, transcribeSeconds, speed, rtf, loadSeconds, words, thermal)
    }
}

enum ClipLength: Int, CaseIterable, Identifiable {
    case five = 5, thirty = 30, full = 0
    var id: Int { rawValue }
    var label: String { self == .full ? "Full episode" : "\(rawValue) min" }
}

@MainActor
final class BenchModel: ObservableObject {
    @Published var source = "https://feeds.megaphone.fm/recodedecode"
    @Published var clip: ClipLength = .five
    @Published var enabled: Set<Engine> = Set(Engine.allCases)
    @Published var status = "Idle"
    @Published var running = false
    @Published var results: [BenchResult] = []
    @Published var episodeTitle = ""

    private let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    var report: String {
        var lines = ["Offload Bench — \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)"]
        if !episodeTitle.isEmpty { lines.append("Audio: \(episodeTitle) (\(clip.label))") }
        lines += results.map(\.summary)
        return lines.joined(separator: "\n")
    }

    func run() async {
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            running = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
        do {
            status = "Finding episode…"
            let audioURL = try await resolveAudioURL(source)
            status = "Downloading episode…"
            let episode = try await download(audioURL)
            status = "Cutting clip…"
            let input = try await makeClip(episode, minutes: clip.rawValue)
            let seconds = try await AVURLAsset(url: input).load(.duration).seconds
            for engine in Engine.allCases where enabled.contains(engine) {
                status = "Running \(engine.rawValue)…"
                do {
                    let result: BenchResult
                    if let model = engine.whisperModel {
                        result = try await runWhisper(engine: engine, model: model, url: input, seconds: seconds)
                    } else {
                        result = try await runApple(url: input, seconds: seconds)
                    }
                    results.append(result)
                } catch {
                    status = "\(engine.rawValue) failed: \(error.localizedDescription)"
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            status = "Done"
        } catch {
            status = "Error: \(error.localizedDescription)"
        }
    }

    // MARK: Audio

    private func resolveAudioURL(_ text: String) async throws -> URL {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)) else { throw BenchError("Not a URL") }
        let lower = url.absoluteString.lowercased()
        if [".mp3", ".m4a", ".wav", ".aac"].contains(where: lower.contains) {
            episodeTitle = url.lastPathComponent
            return url
        }
        // Treat it as an RSS feed and take the newest episode.
        let (data, _) = try await URLSession.shared.data(from: url)
        let xml = String(decoding: data, as: UTF8.self)
        guard let enclosure = xml.firstMatch(of: #/<enclosure[^>]*url="([^"]+)"/#),
              let audio = URL(string: String(enclosure.1).replacingOccurrences(of: "&amp;", with: "&"))
        else { throw BenchError("No episode found in feed") }
        if let item = xml.range(of: "<item"),
           let title = xml[item.lowerBound...].firstMatch(of: #/<title>(?:<!\[CDATA\[)?([^<\]]+)/#) {
            episodeTitle = String(title.1)
        }
        return audio
    }

    private func download(_ url: URL) async throws -> URL {
        let ext = ["mp3", "m4a", "wav", "aac"].first { url.absoluteString.lowercased().contains(".\($0)") } ?? "mp3"
        let dest = docs.appending(path: "episode.\(ext)")
        let (tmp, _) = try await URLSession.shared.download(from: url)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }

    private func makeClip(_ source: URL, minutes: Int) async throws -> URL {
        guard minutes > 0 else { return source }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        let out = docs.appending(path: "clip-\(minutes)min.m4a")
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw BenchError("Cannot export audio clip")
        }
        let wanted = CMTime(seconds: Double(minutes * 60), preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(duration, wanted))
        try await session.export(to: out, as: .m4a)
        return out
    }

    // MARK: Engines

    private func runWhisper(engine: Engine, model: String, url: URL, seconds: Double) async throws -> BenchResult {
        status = "\(engine.rawValue): downloading/compiling model (first run takes minutes)…"
        let start = Date()
        let config = WhisperKitConfig(model: model, verbose: false, prewarm: true, load: true, download: true)
        let whisper = try await WhisperKit(config)
        let load = Date().timeIntervalSince(start)

        var options = DecodingOptions()
        options.language = "en"
        options.temperature = 0
        options.chunkingStrategy = .vad

        status = "\(engine.rawValue): transcribing…"
        let t0 = Date()
        let output = try await whisper.transcribe(audioPath: url.path, decodeOptions: options)
        let elapsed = Date().timeIntervalSince(t0)
        let text = output.map(\.text).joined(separator: " ")
        try? text.write(to: docs.appending(path: "\(model).txt"), atomically: true, encoding: .utf8)
        return makeResult(engine, seconds, load, elapsed, text)
    }

    private func runApple(url: URL, seconds: Double) async throws -> BenchResult {
        status = "Apple: preparing English model…"
        let start = Date()
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw BenchError("English is not supported by SpeechTranscriber on this device")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let load = Date().timeIntervalSince(start)

        status = "Apple: transcribing…"
        let t0 = Date()
        let file = try AVAudioFile(forReading: url)
        let collector = Task { () -> String in
            var text = ""
            for try await result in transcriber.results {
                text += String(result.text.characters) + " "
            }
            return text
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        let text = try await collector.value
        let elapsed = Date().timeIntervalSince(t0)
        try? text.write(to: docs.appending(path: "apple-speechanalyzer.txt"), atomically: true, encoding: .utf8)
        return makeResult(.apple, seconds, load, elapsed, text)
    }

    private func makeResult(_ engine: Engine, _ seconds: Double, _ load: Double, _ elapsed: Double, _ text: String) -> BenchResult {
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return BenchResult(engine: engine, audioSeconds: seconds, loadSeconds: load, transcribeSeconds: elapsed,
                           words: trimmed.split(whereSeparator: \.isWhitespace).count,
                           preview: String(trimmed.prefix(300)), thermal: thermal)
    }
}
