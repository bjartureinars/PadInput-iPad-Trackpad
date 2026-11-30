import AVFoundation

/// Short synthesised cues played through our own audio engine (see git history for why not system sounds).
/// Three styles so the feel can be chosen by ear: soft trackpad thump, mechanical click, airy glass tap.
final class Sounds {
    enum Kind: CaseIterable { case grab, drop, key }
    enum Style: Int, CaseIterable { case soft, click, glass
        var title: String { switch self { case .soft: "Soft"; case .click: "Click"; case .glass: "Glass" } }
    }
    static let shared = Sounds()

    var style: Style = .soft { didSet { if oldValue != style { buildBuffers() } } }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var buffers: [Kind: AVAudioPCMBuffer] = [:]
    private let bufferLock = NSLock()
    private var configured = false
    private var rate: Double { format.sampleRate }

    // MARK: Synthesis

    /// Renders `ms` of audio from a per-sample function of time. Soft-clipped, with a short fade-out so nothing pops.
    private func render(ms: Double, _ f: (Double) -> Double) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(rate * ms / 1000)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        b.frameLength = n
        let p = b.floatChannelData![0]
        for i in 0..<Int(n) {
            let t = Double(i) / rate
            let attack = min(1, t / 0.0006)
            let tail = min(1, Double(Int(n) - i) / 300)
            p[i] = Float(tanh(f(t)) * attack * tail)
        }
        return b
    }

    /// A low "thump" whose pitch settles from `f0` toward `f1` (like a pressed trackpad), plus a tiny soft tick.
    private func thump(f0: Double, f1: Double, glideMs: Double, decayMs: Double, gain: Double, tick: Double, ms: Double) -> AVAudioPCMBuffer {
        var phase = 0.0, lp = 0.0
        return render(ms: ms) { t in
            let f = f1 + (f0 - f1) * exp(-t * 1000 / glideMs)
            phase += 2 * .pi * f / self.rate
            let body = sin(phase) * exp(-t * 1000 / decayMs) * gain
            lp += 0.35 * (Double.random(in: -1...1) - lp)                     // low-passed noise = soft, not hissy
            return body + lp * exp(-t * 1000 / 1.6) * tick
        }
    }

    /// A crisp mechanical tick (high-passed noise) with a short low body.
    private func click(tick: Double, bodyHz: Double, body: Double, ms: Double) -> AVAudioPCMBuffer {
        var lp = 0.0, phase = 0.0
        return render(ms: ms) { t in
            let nz = Double.random(in: -1...1)
            lp += 0.12 * (nz - lp)
            let hp = nz - lp                                                  // keep the bright part
            phase += 2 * .pi * bodyHz / self.rate
            return hp * exp(-t * 1000 / 2.2) * tick + sin(phase) * exp(-t * 1000 / 14) * body
        }
    }

    /// A small glass-like tap: a few inharmonic partials with a fast decay.
    private func glass(_ base: Double, decayMs: Double, gain: Double, ms: Double) -> AVAudioPCMBuffer {
        render(ms: ms) { t in
            let e = exp(-t * 1000 / decayMs)
            return (sin(2 * .pi * base * t) * 0.6 + sin(2 * .pi * base * 1.5 * t) * 0.3 * exp(-t * 1000 / (decayMs * 0.6))
                    + sin(2 * .pi * base * 2.76 * t) * 0.12 * exp(-t * 1000 / (decayMs * 0.35))) * e * gain
        }
    }

    private func buildBuffers() {
        var b: [Kind: AVAudioPCMBuffer] = [:]
        switch style {
        case .soft:
            b[.grab] = thump(f0: 165, f1: 92, glideMs: 22, decayMs: 24, gain: 0.8, tick: 0.18, ms: 120)
            b[.drop] = thump(f0: 250, f1: 150, glideMs: 12, decayMs: 14, gain: 0.45, tick: 0.10, ms: 70)
            b[.key]  = thump(f0: 230, f1: 170, glideMs: 8, decayMs: 9, gain: 0.35, tick: 0.12, ms: 45)
        case .click:
            b[.grab] = click(tick: 0.9, bodyHz: 115, body: 0.5, ms: 90)
            b[.drop] = click(tick: 0.45, bodyHz: 170, body: 0.22, ms: 60)
            b[.key]  = click(tick: 0.5, bodyHz: 200, body: 0.15, ms: 40)
        case .glass:
            b[.grab] = glass(1320, decayMs: 70, gain: 0.34, ms: 220)
            b[.drop] = glass(990, decayMs: 40, gain: 0.22, ms: 140)
            b[.key]  = glass(2100, decayMs: 14, gain: 0.16, ms: 70)
        }
        bufferLock.lock(); buffers = b; bufferLock.unlock()
    }

    // MARK: Engine

    private func configure() {
        guard !configured else { return }
        configured = true
        buildBuffers()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    private func ensureRunning() {
        configure()
        if !engine.isRunning {
            try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            try? engine.start()
        }
        if engine.isRunning && !player.isPlaying { player.play() }
    }

    /// Call early so the first cue has no start-up delay.
    func warmUp() { ensureRunning() }

    func play(_ kind: Kind) {
        ensureRunning()
        bufferLock.lock(); let buf = buffers[kind]; bufferLock.unlock()
        guard engine.isRunning, let buf else { return }
        player.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
    }

    /// Plays a grab then a drop, so a style can be judged from the settings screen.
    func preview() {
        play(.grab)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.play(.drop) }
    }
}
