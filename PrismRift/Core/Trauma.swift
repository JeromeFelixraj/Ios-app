import Foundation

/// Screen shake from a decaying trauma value (shake = trauma squared, smooth summed sines, real-time decay),
/// so small events barely move the picture, big ones punch, and it always settles back to rest.
public final class Trauma {
    public static let decay: Float = 1.6    // per second: a full hit settles in about 0.6 s
    public private(set) var value: Float = 0
    public var scale: Float = 1             // player's shake setting
    private var phase: Float = 0

    public init() {}

    public func add(_ amount: Float) { value = min(1, value + max(0, amount)) }
    public func reset() { value = 0 }

    /// Advance by real elapsed seconds. Returns x, y and roll, each -1..1, already scaled.
    public func sample(dt rawDt: Float) -> (Float, Float, Float) {
        guard value > 0 else { return (0, 0, 0) }
        let dt = max(0, rawDt)
        value = max(0, value - Trauma.decay * dt)
        let s = value * value * scale
        phase += min(dt, 0.1) * 30
        let x = (0.6 * sin(phase * 1.7) + 0.4 * sin(phase * 3.1 + 1.3)) * s
        let y = (0.6 * sin(phase * 2.3 + 0.7) + 0.4 * sin(phase * 3.7)) * s
        let r = sin(phase * 1.1 + 2.1) * s
        return (x, y, r)
    }
}
