import AVFoundation
import Foundation
import Observation
import WhisperKit

/// Microphone capture at 16 kHz mono (what Whisper wants). Audio stays in memory and never leaves the iPad.
final class Recorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples = [Float]()
    private var _level: Float = 0, _peak: Float = 0
    private var converter: AVAudioConverter?
    static let maxSeconds = 90.0

    var level: Float { lock.lock(); defer { lock.unlock() }; return _level }
    var peak: Float { lock.lock(); defer { lock.unlock() }; return _peak }
    var seconds: Double { lock.lock(); defer { lock.unlock() }; return Double(samples.count) / 16_000 }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFormat, to: target) else { throw NSError(domain: "PadInput", code: 1) }
        converter = conv
        lock.lock(); samples.removeAll(keepingCapacity: true); _level = 0; _peak = 0; lock.unlock()
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buf, _ in
            guard let self else { return }
            let ratio = target.sampleRate / inFormat.sampleRate
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * ratio) + 32) else { return }
            var consumed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true; status.pointee = .haveData; return buf
            }
            guard err == nil, let ch = out.floatChannelData?[0] else { return }
            let n = Int(out.frameLength)
            var sum: Float = 0, pk: Float = 0
            for i in 0..<n { let v = ch[i]; sum += v * v; pk = max(pk, abs(v)) }
            let rms = n > 0 ? (sum / Float(n)).squareRoot() : 0
            lock.lock()
            samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: n))
            _level = _level * 0.55 + min(1, rms * 7) * 0.45          // smoothed 0...1 for the on-screen meter
            _peak = max(_peak, pk)
            lock.unlock()
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops capturing and returns the audio.
    func stop() -> [Float] {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])     // back to our sound-effects setup
        lock.lock(); defer { lock.unlock() }
        return samples
    }
}

@MainActor @Observable
final class Dictation {
    enum State: Equatable {
        case idle
        case needsModel                  // asking the user to download first
        case downloading(Double)
        case preparing                   // loading / first-time compilation for the Neural Engine
        case recording
        case transcribing
        case result(String)
        case failed(String)
    }

    /// Argmax's recommendation for iOS: Whisper large-v3 turbo, compressed. Multilingual, includes Icelandic.
    static let variant = "large-v3-v20240930_626MB"
    static let modelSizeText = "626 MB"

    private(set) var state: State = .idle
    private(set) var modelOnDisk = false
    private(set) var modelLoaded = false
    private(set) var level: Float = 0
    private(set) var seconds: Double = 0
    private(set) var loadError: String?

    @ObservationIgnored private var pipe: WhisperKit?
    @ObservationIgnored private let recorder = Recorder()
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var resultTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?

    init() { refreshOnDisk() }

    // MARK: Model

    private var modelFolder: URL {
        URL.documentsDirectory.appending(path: "huggingface/models/argmaxinc/whisperkit-coreml/openai_whisper-\(Self.variant)")
    }

    func refreshOnDisk() {
        // Complete only when every core Core ML component is present (a half-finished download must not count).
        let parts = ["MelSpectrogram.mlmodelc/model.mil", "AudioEncoder.mlmodelc/model.mil", "TextDecoder.mlmodelc/model.mil"]
        modelOnDisk = parts.allSatisfy { FileManager.default.fileExists(atPath: modelFolder.appending(path: $0).path) }
    }

    func download() {
        guard downloadTask == nil else { return }
        state = .downloading(0)
        downloadTask = Task { @MainActor in
            defer { downloadTask = nil }
            do {
                _ = try await WhisperKit.download(variant: Self.variant) { p in
                    Task { @MainActor in if case .downloading = self.state { self.state = .downloading(p.fractionCompleted) } }
                }
                refreshOnDisk()
                await load()
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed("Download failed. Check the iPad's internet connection and try again.")
            }
        }
    }

    func cancelDownload() { downloadTask?.cancel(); downloadTask = nil; state = .idle }

    func deleteModel() {
        pipe = nil; modelLoaded = false
        try? FileManager.default.removeItem(at: modelFolder)
        refreshOnDisk(); state = .idle
    }

    /// Loads the model into memory (the very first time this compiles it for the Neural Engine, which can take minutes).
    func load() async {
        refreshOnDisk()
        guard modelOnDisk, !modelLoaded else { return }
        state = .preparing
        do {
            pipe = try await WhisperKit(WhisperKitConfig(modelFolder: modelFolder.path, verbose: false, prewarm: true, load: true, download: false))
            modelLoaded = true
            if state == .preparing { state = .idle }
        } catch {
            loadError = String(describing: error)
            state = .failed("Couldn't load the dictation model. Try deleting and downloading it again in Settings.")
        }
    }

    // MARK: Recording

    /// Mic button: start, or stop and transcribe.
    func toggle(language: String?, send: @escaping (String) -> Bool) {
        switch state {
        case .recording: finish(language: language, send: send)
        case .transcribing, .preparing, .downloading: break
        case .needsModel: state = .idle
        default:
            guard modelOnDisk else { state = .needsModel; return }
            Task { @MainActor in
                if !modelLoaded { await load() }
                guard modelLoaded else { return }
                await beginRecording()
            }
        }
    }

    private func beginRecording() async {
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else { state = .failed("Microphone access is off. Turn it on for PadInput in Settings → Privacy & Security → Microphone."); return }
        do {
            try recorder.start()
        } catch {
            state = .failed("Couldn't start the microphone."); return
        }
        resultTask?.cancel()
        state = .recording
        meterTask = Task { @MainActor in
            while !Task.isCancelled, state == .recording {
                level = recorder.level; seconds = recorder.seconds
                if seconds >= Recorder.maxSeconds { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func cancelRecording() {
        guard state == .recording else { return }
        meterTask?.cancel(); _ = recorder.stop(); Sounds.shared.warmUp(); state = .idle
    }

    private func finish(language: String?, send: @escaping (String) -> Bool) {
        meterTask?.cancel()
        let audio = recorder.stop()
        let peak = recorder.peak
        Sounds.shared.warmUp()
        level = 0
        guard audio.count > 16_000 / 4, peak > 0.012 else { show(.failed("I didn't hear anything. Try again, closer to the iPad.")); return }
        state = .transcribing
        Task { @MainActor in
            guard let pipe else { state = .idle; return }
            do {
                let text = try await Self.transcribe(pipe, audio, language: language)
                guard !text.isEmpty else { show(.failed("I couldn't make out any words.")); return }
                if send(text) { show(.result(text)) } else { show(.failed("Not connected to your Mac, so nothing was typed.")) }
            } catch {
                show(.failed("Transcription failed."))
            }
        }
    }

    private static func transcribe(_ pipe: WhisperKit, _ audio: [Float], language: String?) async throws -> String {
        var opts = DecodingOptions(task: .transcribe, language: language, temperature: 0, detectLanguage: language == nil,
                                   skipSpecialTokens: true, withoutTimestamps: true, wordTimestamps: false)
        if audio.count > 16_000 * 28 { opts.chunkingStrategy = .vad }
        let results = try await pipe.transcribe(audioArray: audio, decodeOptions: opts)
        var text = results.map(\.text).joined(separator: " ")
        text = text.replacingOccurrences(of: #"\[[A-Za-z_ ]+\]|\([A-Za-z ]+\)|<\|[^|]*\|>"#, with: "", options: .regularExpression)
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Shows a result or error for a few seconds, then returns to idle (unless something newer happened).
    private func show(_ s: State) {
        state = s
        resultTask?.cancel()
        resultTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(s == .idle ? 0 : 3.5))
            if !Task.isCancelled, state == s { state = .idle }
        }
    }

    func dismiss() { resultTask?.cancel(); if case .recording = state { return }; if case .transcribing = state { return }; state = .idle }

    // MARK: Test hook (only when launched with PADINPUT_DICTATION_WAV): transcribe a file and write the result to Documents.

    nonisolated static func writeTestResult(_ t: String) { try? t.write(to: URL.documentsDirectory.appending(path: "dictation-selftest.txt"), atomically: true, encoding: .utf8) }

    func selfTest(path: String, language: String?) async {
        let write = Dictation.writeTestResult
        let t0 = Date()
        if !modelOnDisk {
            do { _ = try await WhisperKit.download(variant: Self.variant) { p in write("downloading \(Int(p.fractionCompleted * 100))%") } } catch { write("download failed: \(error)"); return }
            refreshOnDisk()
        }
        let tDownloaded = Date().timeIntervalSince(t0)
        await load()
        let tLoaded = Date().timeIntervalSince(t0) - tDownloaded
        guard let pipe else { write("load failed: \(loadError ?? "unknown")"); return }
        do {
            let full = path.hasPrefix("/") ? path : URL.documentsDirectory.appending(path: path).path
            let audio = try AudioProcessor.loadAudioAsFloatArray(fromPath: full)
            let t1 = Date()
            let text = try await Self.transcribe(pipe, audio, language: language)
            write(String(format: "OK download %.0fs, load %.0fs, transcribe %.2fs for %.1fs audio\n%@", tDownloaded, tLoaded, Date().timeIntervalSince(t1), Double(audio.count) / 16_000, text))
        } catch { write("transcribe failed: \(error)") }
    }
}
