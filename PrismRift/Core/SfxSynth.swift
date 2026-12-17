import Foundation

/// Gun and UI sounds, synthesised at launch so the app ships no third-party audio. Same recipes as Android.
public enum SfxSynth {
    public static let sampleRate: Float = 22050

    public static func all() -> [String: [Float]] {
        var rng = Rng(seed: 12345)
        var s: [String: [Float]] = [:]
        s["PISTOL"] = shot(0.35, 0.045, 140, 0.10, 0.55, &rng)
        s["SMG"] = shot(0.25, 0.035, 160, 0.06, 0.6, &rng)
        s["RIFLE"] = shot(0.45, 0.055, 100, 0.14, 0.45, &rng)
        s["SNIPER"] = shot(1.1, 0.11, 60, 0.40, 0.3, &rng)
        s["SHOTGUN"] = shot(0.8, 0.09, 70, 0.28, 0.35, &rng)
        s["LMG"] = shot(0.45, 0.06, 85, 0.13, 0.4, &rng)
        s["magout"] = clicks(0.22, [0, 0.07], &rng)
        s["magin"] = mix(shot(0.16, 0.014, 170, 0.03, 0.25, &rng), clicks(0.16, [0, 0.035], &rng), 0.7)
        s["rack"] = mix(clicks(0.30, [0, 0.10, 0.13], &rng), shot(0.30, 0.01, 240, 0.02, 0.5, &rng), 0.35)
        s["shell"] = clicks(0.12, [0, 0.03], &rng)
        s["empty"] = clicks(0.12, [0], &rng)
        s["switch"] = clicks(0.35, [0, 0.18], &rng)
        s["hit"] = tone(0.07, 1900, 0.02)
        s["kill"] = chord(0.35, [880, 1320])
        s["hurt"] = shot(0.25, 0.06, 55, 0.08, 0.05, &rng)
        s["pickup"] = chord(0.4, [660, 990, 1320])
        s["boom"] = shot(1.4, 0.20, 45, 0.5, 0.25, &rng)
        s["zap"] = tone(0.25, 520, 0.08)
        s["round"] = chord(0.9, [523, 659, 784, 1046])
        s["ui"] = tone(0.05, 1200, 0.012)
        s["warn"] = chord(0.22, [740, 740])
        return s
    }

    /// Noise crack + low body thump + decaying room tail, darkened by a one-pole low-pass, with slap-back echo.
    static func shot(_ dur: Float, _ crack: Float, _ thumpHz: Float, _ tail: Float, _ bright: Float, _ rng: inout Rng) -> [Float] {
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        var lp: Float = 0
        let a = 0.15 + bright * 0.7
        for i in 0..<n {
            let t = Float(i) / sampleRate
            lp += (rng.next() * 2 - 1 - lp) * a
            let env: Float = exp(-t / crack) + 0.35 * exp(-t / tail)
            let phase: Float = 2 * Float.pi * thumpHz * t * (1 - t * 0.8)
            let body: Float = sin(phase) * exp(-t / (crack * 1.6))
            let attack: Float = t < 0.002 ? t / 0.002 : 1
            out[i] = (lp * env * 0.9 + body * 0.8) * attack
        }
        let d = Int(0.07 * sampleRate)
        if n > d { for i in d..<n { out[i] += out[i - d] * 0.25 } }
        return normalise(out, 0.95)
    }

    static func clicks(_ dur: Float, _ at: [Float], _ rng: inout Rng) -> [Float] {
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for s in at {
            let st = Int(s * sampleRate)
            for j in 0..<Int(0.03 * sampleRate) {
                let i = st + j
                if i >= n { break }
                let t = Float(j) / sampleRate
                let noise: Float = (rng.next() * 2 - 1) * 0.6
                let ping: Float = sin(2 * Float.pi * 2400 * t) * 0.5
                out[i] += (noise + ping) * exp(-t / 0.006)
            }
        }
        return normalise(out, 0.7)
    }

    static func mix(_ a: [Float], _ b: [Float], _ g: Float) -> [Float] {
        var out = [Float](repeating: 0, count: max(a.count, b.count))
        for i in a.indices { out[i] += a[i] }
        for i in b.indices { out[i] += b[i] * g }
        return normalise(out, 0.8)
    }

    static func tone(_ dur: Float, _ hz: Float, _ decay: Float) -> [Float] {
        var out = [Float](repeating: 0, count: Int(dur * sampleRate))
        for i in out.indices {
            let t = Float(i) / sampleRate
            out[i] = sin(2 * Float.pi * hz * t) * exp(-t / decay)
        }
        return normalise(out, 0.6)
    }

    static func chord(_ dur: Float, _ notes: [Float]) -> [Float] {
        normalise((0..<Int(dur * sampleRate)).map { i in
            let t = Float(i) / sampleRate
            var v: Float = 0
            for (k, hz) in notes.enumerated() {
                let st = Float(k) * 0.06
                if t >= st {
                    let u: Float = t - st
                    v += sin(2 * Float.pi * hz * u) * exp(-u / 0.12)
                }
            }
            return v
        }, 0.5)
    }

    static func normalise(_ a: [Float], _ peak: Float) -> [Float] {
        var m: Float = 1e-6
        for x in a { m = max(m, abs(x)) }
        return a.map { $0 / m * peak }
    }
}
