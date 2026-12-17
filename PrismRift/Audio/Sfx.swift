import AVFoundation

/// Plays the synthesised sounds through a small pool of player nodes so rapid fire can overlap.
final class Sfx {
    private let engine = AVAudioEngine()
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var players: [AVAudioPlayerNode] = []
    private var varis: [AVAudioUnitVarispeed] = []
    private var next = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(SfxSynth.sampleRate), channels: 1)!
    private let queue = DispatchQueue(label: "prism.sfx")
    var muted = false

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        for _ in 0..<10 {
            let p = AVAudioPlayerNode(), v = AVAudioUnitVarispeed()
            engine.attach(p); engine.attach(v)
            engine.connect(p, to: v, format: format)
            engine.connect(v, to: engine.mainMixerNode, format: format)
            players.append(p); varis.append(v)
        }
        queue.async { [weak self] in
            guard let self else { return }
            var made: [String: AVAudioPCMBuffer] = [:]
            for (name, samples) in SfxSynth.all() {
                guard let buf = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(samples.count)) else { continue }
                buf.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { src in buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count) }
                made[name] = buf
            }
            DispatchQueue.main.async { self.buffers = made }
        }
        try? engine.start()
    }

    func play(_ name: String, volume: Float = 1, rate: Float = 1) {
        guard !muted, let buf = buffers[name] else { return }
        if !engine.isRunning { try? engine.start() }
        let i = next; next = (next + 1) % players.count
        let p = players[i]
        p.stop()
        varis[i].rate = max(0.5, min(2, rate))
        p.volume = volume
        p.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        p.play()
    }

    func gun(_ kind: SoundKind) { play(kind.rawValue, rate: 0.94 + Float.random(in: 0...0.12)) }
}
