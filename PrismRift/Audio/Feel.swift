import CoreHaptics
import UIKit

/// One place for game feel. Every event picks a tier, and the tier decides its screen shake and haptic
/// pattern, so feedback stays proportional across the game (same tiers and numbers as Android's Feel).
final class Feel {
    /// 0 = full, 1 = reduced (less shake, no flashes), 2 = minimal (no shake, no vibration).
    var preset = 0 { didSet { preset = max(0, min(2, preset)); trauma.scale = shakeScale } }
    var shakeScale: Float { preset == 0 ? 1 : (preset == 1 ? 0.45 : 0) }
    var hapticScale: Float { preset == 0 ? 1 : (preset == 1 ? 0.7 : 0) }
    var reduceFlash: Bool { preset >= 1 }
    static let presetNames = ["FULL SHAKE + VIBRATION", "REDUCED SHAKE, NO FLASH", "NO SHAKE OR VIBRATION"]

    let trauma = Trauma()
    private var engine: CHHapticEngine?
    private var lastSample = CACurrentMediaTime()

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        engine = try? CHHapticEngine()
        engine?.isAutoShutdownEnabled = true
        engine?.resetHandler = { [weak self] in try? self?.engine?.start() }
        try? engine?.start()
    }

    /// Call once per frame. x, y and roll in -1..1.
    func sampleShake() -> (Float, Float, Float) {
        let now = CACurrentMediaTime()
        let dt = Float(now - lastSample)
        lastSample = now
        return trauma.sample(dt: dt)
    }

    /// Plays (milliseconds, strength 0..255) steps back to back. Strength 0 is a pause.
    private func buzz(_ steps: [Int]) {
        let k = hapticScale
        guard k > 0, let engine else { return }
        var events: [CHHapticEvent] = []
        var t: TimeInterval = 0
        var i = 0
        while i + 1 < steps.count {
            let ms = Double(steps[i]) / 1000, s = Float(steps[i + 1]) / 255 * k
            if s > 0 {
                let p = [CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1, s)),
                         CHHapticEventParameter(parameterID: .hapticSharpness, value: ms < 0.02 ? 0.8 : 0.35)]
                events.append(ms < 0.02 ? CHHapticEvent(eventType: .hapticTransient, parameters: p, relativeTime: t)
                                        : CHHapticEvent(eventType: .hapticContinuous, parameters: p, relativeTime: t, duration: ms))
            }
            t += ms
            i += 2
        }
        guard !events.isEmpty, let pattern = try? CHHapticPattern(events: events, parameters: []),
              let player = try? engine.makePlayer(with: pattern) else { return }
        try? engine.start()
        try? player.start(atTime: CHHapticTimeImmediate)
    }

    // Small tier: your own shot. A sharp kick whose weight matches the gun.
    func shot(_ kind: SoundKind) {
        switch kind {
        case .pistol: trauma.add(0.16); buzz([16, 210, 14, 60])
        case .smg: trauma.add(0.09); buzz([10, 130])
        case .rifle: trauma.add(0.12); buzz([13, 170, 8, 50])
        case .lmg: trauma.add(0.13); buzz([14, 190, 8, 60])
        case .shotgun: trauma.add(0.42); buzz([30, 255, 25, 120, 30, 50])
        case .sniper: trauma.add(0.50); buzz([36, 255, 30, 140, 40, 60])
        }
    }
    /// Small tier: your bullet landed. Two crisp ticks, clearly different from recoil.
    func hitLanded() { buzz([8, 255, 28, 0, 8, 160]) }
    /// Large tier: you scored a kill.
    func kill() { trauma.add(0.35); buzz([14, 255, 40, 0, 24, 255, 30, 0, 60, 140]) }
    /// Medium tier: you were hit. A heavy thud that grows with the damage.
    func hurt(_ damage: Int) {
        let d = max(5, min(100, damage))
        trauma.add(0.30 + Float(d) * 0.004)
        buzz([45 + d, 255, 20, 0, 60, 130, 60, 60])
    }
    /// Large tier: knocked down or killed.
    func down() { trauma.add(1); buzz([140, 255, 30, 0, 110, 200, 30, 0, 130, 120, 160, 50]) }
    func explosion() { trauma.add(0.6); buzz([60, 255, 50, 120, 60, 50]) }
    func empty() { buzz([8, 110]) }
    func pickup() { buzz([12, 140, 40, 0, 18, 220]) }
    func revived() { buzz([20, 120, 40, 0, 30, 200, 40, 0, 50, 255]) }
    func uiTick() { buzz([6, 90]) }
    func reload(_ cue: ReloadCue.Kind) {
        switch cue {
        case .magOut: trauma.add(0.06); buzz([10, 140])
        case .magIn: trauma.add(0.14); buzz([22, 240, 14, 70])
        case .rack: trauma.add(0.10); buzz([10, 200, 50, 0, 12, 230])
        case .shell: trauma.add(0.05); buzz([10, 150])
        }
    }
}
