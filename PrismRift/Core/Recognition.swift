import Foundation

/// An upright RGBA8 picture, top-left origin, rows packed (width * 4 bytes).
public struct RGBAImage {
    public let width: Int
    public let height: Int
    public let bytes: [UInt8]
    public init(width: Int, height: Int, bytes: [UInt8]) { self.width = width; self.height = height; self.bytes = bytes }
    @inline(__always) func pixel(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2])
    }
}

public struct Rect: Equatable {
    public var left, top, right, bottom: Float
    public init(_ l: Float, _ t: Float, _ r: Float, _ b: Float) { left = l; top = t; right = r; bottom = b }
    public var width: Float { right - left }
    public var height: Float { bottom - top }
    public var centerX: Float { (left + right) / 2 }
    public func inset(_ dx: Float, _ dy: Float) -> Rect { Rect(left + dx, top + dy, right - dx, bottom - dy) }
    public func contains(_ x: Float, _ y: Float) -> Bool { x >= left && x < right && y >= top && y < bottom }
}

/// Body joints in image pixels (already filtered by confidence). Same joints Android reads from ML Kit.
public struct BodyJoints {
    public var leftShoulder, rightShoulder, leftHip, rightHip, leftKnee, rightKnee: SIMD2<Float>?
    public init(leftShoulder: SIMD2<Float>? = nil, rightShoulder: SIMD2<Float>? = nil, leftHip: SIMD2<Float>? = nil,
                rightHip: SIMD2<Float>? = nil, leftKnee: SIMD2<Float>? = nil, rightKnee: SIMD2<Float>? = nil) {
        self.leftShoulder = leftShoulder; self.rightShoulder = rightShoulder; self.leftHip = leftHip
        self.rightHip = rightHip; self.leftKnee = leftKnee; self.rightKnee = rightKnee
    }
}

/// Clothing-colour fingerprint of the torso and legs, bit-compatible with Android's Signature,
/// so an iPhone can recognise a player who scanned on Android and the other way round.
public enum Signature {
    static let hueBins = 12, satBins = 3, grayBins = 4
    public static let region = hueBins * satBins + grayBins   // 40
    public static let size = region * 2                       // torso + legs

    public static func from(_ img: RGBAImage, _ j: BodyJoints) -> [Float]? {
        let ls = j.leftShoulder, rs = j.rightShoulder, lh = j.leftHip, rh = j.rightHip
        var torso: Rect
        if let ls, let rs, lh != nil || rh != nil {
            let hipY = max(lh?.y ?? 0, rh?.y ?? 0)
            torso = Rect(min(ls.x, rs.x), min(ls.y, rs.y), max(ls.x, rs.x), hipY)
        } else if let ls, let rs {
            let sw = abs(ls.x - rs.x)
            torso = Rect(min(ls.x, rs.x), min(ls.y, rs.y), max(ls.x, rs.x), max(ls.y, rs.y) + sw * 1.3)
        } else if let lh, let rh {
            let hw = max(20, abs(lh.x - rh.x))
            torso = Rect(min(lh.x, rh.x) - hw * 0.2, min(lh.y, rh.y) - hw * 1.4, max(lh.x, rh.x) + hw * 0.2, max(lh.y, rh.y))
        } else { return nil }
        if torso.width < 6 { torso = torso.inset(-6, 0) }
        torso = torso.inset(torso.width * 0.16, torso.height * 0.16)
        let torsoH = hist(img, torso)
        var legsH: [Float]? = nil
        if let lh, let rh, j.leftKnee != nil || j.rightKnee != nil {
            let kneeY = max(j.leftKnee?.y ?? 0, j.rightKnee?.y ?? 0)
            var legs = Rect(min(lh.x, rh.x), min(lh.y, rh.y), max(lh.x, rh.x), kneeY)
            if legs.height > 8 { legs = legs.inset(legs.width * 0.12, legs.height * 0.12); legsH = hist(img, legs) }
        }
        if torsoH == nil && legsH == nil { return nil }
        var out = [Float](repeating: 0, count: size)
        if let t = torsoH { for i in 0..<region { out[i] = t[i] } }
        if let l = legsH { for i in 0..<region { out[region + i] = l[i] } }
        return out
    }

    /// Android's Color.colorToHSV: h 0..360, s and v 0..1.
    static func hsv(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (Float, Float, Float) {
        let rf = Float(r) / 255, gf = Float(g) / 255, bf = Float(b) / 255
        let mx = max(rf, gf, bf), mn = min(rf, gf, bf), d = mx - mn
        var h: Float = 0
        if d > 0 {
            if mx == rf { h = (gf - bf) / d } else if mx == gf { h = 2 + (bf - rf) / d } else { h = 4 + (rf - gf) / d }
            h *= 60
            if h < 0 { h += 360 }
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }

    static func hist(_ img: RGBAImage, _ r: Rect) -> [Float]? {
        let l = max(0, min(img.width - 1, Int(r.left))), rr = max(0, min(img.width - 1, Int(r.right)))
        let t = max(0, min(img.height - 1, Int(r.top))), b = max(0, min(img.height - 1, Int(r.bottom)))
        if rr - l < 4 || b - t < 4 { return nil }
        var h = [Float](repeating: 0, count: region)
        let step = max(1, Int((Double((rr - l) * (b - t)) / 900).squareRoot()))
        var n = 0
        var y = t
        while y <= b {
            var x = l
            while x <= rr {
                let (pr, pg, pb) = img.pixel(x, y)
                let (hh, s, v) = hsv(pr, pg, pb)
                if s < 0.22 || v < 0.18 {
                    h[hueBins * satBins + max(0, min(grayBins - 1, Int(v * Float(grayBins))))] += 1
                } else {
                    let hb = max(0, min(hueBins - 1, Int(hh / 360 * Float(hueBins))))
                    let sb = max(0, min(satBins - 1, Int((s - 0.22) / 0.78 * Float(satBins))))
                    h[hb * satBins + sb] += 1
                }
                n += 1
                x += step
            }
            y += step
        }
        if n == 0 { return nil }
        return h.map { $0 / Float(n) }
    }

    /// Bhattacharyya similarity of two normalised histograms, 0..1, or -1 when a region is missing.
    static func bc(_ a: [Float], _ ao: Int, _ b: [Float], _ bo: Int) -> Float {
        var sa: Float = 0, sb: Float = 0
        for i in 0..<region { sa += a[ao + i]; sb += b[bo + i] }
        if sa < 0.5 || sb < 0.5 { return -1 }
        var s: Float = 0
        for i in 0..<region { s += (a[ao + i] * b[bo + i]).squareRoot() }
        return s
    }

    public static func similarity(_ live: [Float], _ stored: [Float]) -> Float {
        guard live.count >= size, stored.count >= size else { return 0 }
        let t = bc(live, 0, stored, 0), l = bc(live, region, stored, region)
        if t < 0 && l < 0 { return 0 }
        if t < 0 { return l * 0.9 }
        if l < 0 { return t }
        return t * 0.65 + l * 0.35
    }
}

/// What the game has learned about one player from their training scan. "c" (colour samples) and "e"
/// (Android MobileNet embeddings) are the Android format. iPhones add "ae": Apple Vision feature prints,
/// which Android ignores. iPhones send an empty "e" so Android falls back to colour for them.
public struct Profile {
    public var colors: [[Float]]
    public var embs: [[Float]]        // Android embeddings (unused on iPhone, kept for relaying)
    public var appleEmbs: [[Float]]   // Apple feature prints, compared iPhone to iPhone only

    public init(colors: [[Float]], embs: [[Float]] = [], appleEmbs: [[Float]] = []) {
        self.colors = colors; self.embs = embs; self.appleEmbs = appleEmbs
    }

    public func toJSON() -> JSON {
        ["c": colors.map { $0.map { Double($0) } }, "e": embs.map(Profile.quantise), "ae": appleEmbs.map(Profile.quantise)]
    }

    public static func from(_ o: JSON) -> Profile {
        let c: [[Float]] = o.arr("c").compactMap { ($0 as? [Any])?.compactMap { ($0 as? NSNumber)?.floatValue } }
        let e = o.arr("e").compactMap { ($0 as? String).flatMap(dequantise) }
        let ae = o.arr("ae").compactMap { ($0 as? String).flatMap(dequantise) }
        return Profile(colors: c, embs: e, appleEmbs: ae)
    }

    /// 4-byte big-endian float scale, then one signed byte per value; Base64 without line breaks.
    public static func quantise(_ v: [Float]) -> String {
        var m: Float = 1e-6
        for x in v { m = max(m, abs(x)) }
        var b = [UInt8](repeating: 0, count: v.count + 4)
        let bits = m.bitPattern
        b[0] = UInt8((bits >> 24) & 255); b[1] = UInt8((bits >> 16) & 255); b[2] = UInt8((bits >> 8) & 255); b[3] = UInt8(bits & 255)
        for i in v.indices {
            let q = max(-127, min(127, Int(v[i] / m * 127)))
            b[i + 4] = UInt8(bitPattern: Int8(q))
        }
        return Data(b).base64EncodedString()
    }

    public static func dequantise(_ s: String) -> [Float]? {
        guard let d = Data(base64Encoded: s), d.count >= 4 else { return nil }
        let b = [UInt8](d)
        let bits = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
        let m = Float(bitPattern: bits)
        return (4..<b.count).map { Float(Int8(bitPattern: b[$0])) / 127 * m }
    }
}

public enum Matcher {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return d / ((na * nb).squareRoot() + 1e-6)
    }

    /// Distance-based score for Apple feature prints (smaller distance is more alike).
    static func appleScore(_ live: [Float], _ samples: [[Float]]) -> Float {
        let s = samples.filter { $0.count == live.count }.map { cosine(live, $0) }.sorted(by: >)
        guard !s.isEmpty else { return -1 }
        let top = s.prefix(3).reduce(0, +) / Float(min(3, s.count))
        return max(0, min(1, (top - 0.55) / 0.40))
    }

    /// 0..1 score of a live observation against one player's learned samples.
    public static func score(liveColor: [Float]?, liveEmb: [Float]?, _ p: Profile) -> Float {
        var color: Float = -1
        if let lc = liveColor, !p.colors.isEmpty {
            let s = p.colors.map { Signature.similarity(lc, $0.count >= Signature.size ? $0 : $0 + [Float](repeating: 0, count: Signature.size - $0.count)) }
                .sorted(by: >)
            color = s.prefix(3).reduce(0, +) / Float(min(3, s.count))
        }
        var emb: Float = -1
        if let le = liveEmb, !p.appleEmbs.isEmpty { emb = appleScore(le, p.appleEmbs) }
        if color < 0 && emb < 0 { return 0 }
        if color < 0 { return emb }
        if emb < 0 { return color }
        return emb * 0.6 + color * 0.4
    }
}

/// Smooths per-player scores over frames and decides who is under the crosshair (Android's updateIdentity).
public final class IdentityTracker {
    private var ema: [Int: Float] = [:]
    private var trackCenterX: Float = -1
    private var lastBodyAt: Int64 = 0
    public private(set) var targetId = -1
    public init() {}

    public func reset() { ema.removeAll(); targetId = -1 }

    public func update(bodyCenterX: Float?, color: [Float]?, emb: [Float]?, at t: Int64,
                       profiles: [Int: Profile], present: Set<Int>, me: Int) {
        guard let cx = bodyCenterX else {
            if t - lastBodyAt > 800 { reset() }
            return
        }
        if trackCenterX >= 0 && abs(cx - trackCenterX) > 0.3 { ema.removeAll() }
        trackCenterX = cx; lastBodyAt = t
        if color != nil || emb != nil {
            for (id, prof) in profiles where id != me {
                let s = Matcher.score(liveColor: color, liveEmb: emb, prof)
                ema[id] = ema[id].map { $0 * 0.6 + s * 0.4 } ?? s
            }
        }
        let sorted = ema.filter { present.contains($0.key) }.sorted { $0.value > $1.value }
        guard let best = sorted.first else { targetId = -1; return }
        let second = sorted.count > 1 ? sorted[1].value : 0
        let need: Float = sorted.count == 1 ? 0.42 : 0.5
        targetId = best.value >= need && (sorted.count == 1 || best.value - second >= 0.06) ? best.key : -1
    }
}
