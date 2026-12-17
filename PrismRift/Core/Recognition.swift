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

    /// Per-channel correction (red, green, blue) that pulls the scene half way towards neutral grey at a middle
    /// brightness, so clothing colours read alike under warm lamps, shade and sun. Same numbers as Android 0.11.
    public static func lightGain(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
        let mean = (r + g + b) / 3
        if mean < 4 { return SIMD3(1, 1, 1) }
        let level = max(0.6, min(1.8, 115 / mean))
        func ch(_ c: Float) -> Float { max(0.5, min(2.2, (1 + 0.5 * (mean / max(c, 1) - 1)) * (1 + 0.5 * (level - 1)))) }
        return SIMD3(ch(r), ch(g), ch(b))
    }

    public static func from(_ img: RGBAImage, _ j: BodyJoints, gain: SIMD3<Float>? = nil) -> [Float]? {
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
        let torsoH = hist(img, torso, gain)
        var legsH: [Float]? = nil
        if let lh, let rh, j.leftKnee != nil || j.rightKnee != nil {
            let kneeY = max(j.leftKnee?.y ?? 0, j.rightKnee?.y ?? 0)
            var legs = Rect(min(lh.x, rh.x), min(lh.y, rh.y), max(lh.x, rh.x), kneeY)
            if legs.height > 8 { legs = legs.inset(legs.width * 0.12, legs.height * 0.12); legsH = hist(img, legs, gain) }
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

    static func hist(_ img: RGBAImage, _ r: Rect, _ gain: SIMD3<Float>? = nil) -> [Float]? {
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
                var (pr, pg, pb) = img.pixel(x, y)
                if let g = gain {
                    pr = UInt8(min(255, Int(Float(pr) * g.x))); pg = UInt8(min(255, Int(Float(pg) * g.y))); pb = UInt8(min(255, Int(Float(pb) * g.z)))
                }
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

/// One look at a person: clothing colours, Apple feature prints of the whole body, the torso and the legs,
/// and a body-shape ratio.
public struct Sample {
    public var color: [Float]?
    public var emb: [Float]?
    public var torso: [Float]?
    public var legs: [Float]?
    public var shape: Float          // torso length / upper-leg length, 0 when unknown
    public init(color: [Float]? = nil, emb: [Float]? = nil, torso: [Float]? = nil, legs: [Float]? = nil, shape: Float = 0) {
        self.color = color; self.emb = emb; self.torso = torso; self.legs = legs; self.shape = shape
    }
}

/// What the game has learned about one player from their training scan. "c" (colour samples), "s" (body shape)
/// and Android's "e", "t", "l" (MediaPipe embeddings) are the shared format. iPhones add "ae", "at", "al": Apple
/// feature prints of the whole body, torso and legs, which only iPhones compare. An iPhone sends an empty "e",
/// so Android falls back to colour and shape for it, and the other way round.
public struct Profile {
    public var colors: [[Float]]
    public var embs: [[Float]]        // Android embeddings: kept for relaying, never compared here
    public var appleEmbs: [[Float]]   // whole body, including the trained variants
    public var appleTorso: [[Float]]
    public var appleLegs: [[Float]]
    public var shape: Float

    public init(colors: [[Float]], embs: [[Float]] = [], appleEmbs: [[Float]] = [], appleTorso: [[Float]] = [],
                appleLegs: [[Float]] = [], shape: Float = 0) {
        self.colors = colors; self.embs = embs; self.appleEmbs = appleEmbs
        self.appleTorso = appleTorso; self.appleLegs = appleLegs; self.shape = shape
    }

    public func toJSON() -> JSON {
        var o: JSON = ["c": colors.map { $0.map { Double($0) } }, "e": embs.map(Profile.quantise), "ae": appleEmbs.map(Profile.quantise)]
        if !appleTorso.isEmpty { o["at"] = appleTorso.map(Profile.quantise) }
        if !appleLegs.isEmpty { o["al"] = appleLegs.map(Profile.quantise) }
        if shape > 0 { o["s"] = Double(shape) }
        return o
    }

    public static func from(_ o: JSON) -> Profile {
        let c: [[Float]] = o.arr("c").compactMap { ($0 as? [Any])?.compactMap { ($0 as? NSNumber)?.floatValue } }
        func d(_ k: String) -> [[Float]] { o.arr(k).compactMap { ($0 as? String).flatMap(dequantise) } }
        let s = (o["s"] as? NSNumber)?.floatValue ?? 0
        return Profile(colors: c, embs: d("e"), appleEmbs: d("ae"), appleTorso: d("at"), appleLegs: d("al"), shape: s)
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

/// Sightings this phone was very sure about during the match. Matched alongside the scan, never sent.
public struct LiveMemory {
    public static let max = 24
    public var colors: [[Float]] = [], embs: [[Float]] = [], torso: [[Float]] = [], legs: [[Float]] = []
    private var next = 0
    public init() {}
    public mutating func learn(_ s: Sample) {
        func put(_ l: inout [[Float]], _ v: [Float]?) {
            guard let v else { return }
            if l.count < Self.max { l.append(v) } else { l[next % Self.max] = v }
        }
        put(&colors, s.color); put(&embs, s.emb); put(&torso, s.torso); put(&legs, s.legs)
        next += 1
    }
    public var count: Int { Swift.max(embs.count, colors.count) }
}

/// Per-player score scales worked out when the match starts. Index 0 whole body, 1 torso, 2 legs, 3 colours.
public struct Calib: Equatable {
    public var base: [Float]
    public var span: [Float]
    public init(base: [Float], span: [Float]) { self.base = base; self.span = span }
    public func norm(_ kind: Int, _ raw: Float) -> Float { max(0, min(1, (raw - base[kind]) / span[kind])) }
    /// Used until training has run, and for a player nobody can be compared with.
    public static let standard = Calib(base: [0.45, 0.45, 0.45, 0.55], span: [0.45, 0.45, 0.45, 0.40])
}

public enum Matcher {
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return d / ((na * nb).squareRoot() + 1e-6)
    }

    /// Mean of the three closest samples of the same length, skipping index `skip` of `a`. -1 when none compare.
    public static func rawEmb(_ live: [Float], _ a: [[Float]], _ b: [[Float]] = [], skip: Int = -1) -> Float {
        var top: [Float] = []
        func add(_ v: [Float]) {
            guard v.count == live.count else { return }
            top.append(cosine(live, v)); top.sort(by: >); if top.count > 3 { top.removeLast() }
        }
        for i in a.indices where i != skip { add(a[i]) }
        for v in b { add(v) }
        return top.isEmpty ? -1 : top.reduce(0, +) / Float(top.count)
    }

    static func padded(_ v: [Float]) -> [Float] { v.count >= Signature.size ? v : v + [Float](repeating: 0, count: Signature.size - v.count) }

    public static func rawColor(_ live: [Float], _ a: [[Float]], _ b: [[Float]] = [], skip: Int = -1) -> Float {
        var s: [Float] = []
        for i in a.indices where i != skip { s.append(Signature.similarity(live, padded(a[i]))) }
        for v in b { s.append(Signature.similarity(live, padded(v))) }
        if s.isEmpty { return -1 }
        s.sort(by: >)
        let t = s.prefix(3)
        return t.reduce(0, +) / Float(t.count)
    }

    /// 0..1 score of a live sighting against one player (Android 0.11 rules).
    public static func score(_ live: Sample, _ p: Profile, _ c: Calib = .standard, memory m: LiveMemory = LiveMemory()) -> Float {
        var parts: [Float] = []
        if let v = live.emb { let r = rawEmb(v, p.appleEmbs, m.embs); if r > -1 { parts.append(c.norm(0, r)) } }
        if let v = live.torso { let r = rawEmb(v, p.appleTorso, m.torso); if r > -1 { parts.append(c.norm(1, r)) } }
        if let v = live.legs { let r = rawEmb(v, p.appleLegs, m.legs); if r > -1 { parts.append(c.norm(2, r)) } }
        // the two best parts decide: a phone and raised arms in front of the chest must not sink a good legs match
        parts.sort(by: >)
        let emb: Float = parts.isEmpty ? -1 : (parts.count == 1 ? parts[0] : (parts[0] + parts[1]) / 2)
        var color: Float = -1
        if let v = live.color { let r = rawColor(v, p.colors, m.colors); if r > -1 { color = c.norm(3, r) } }
        var s: Float
        if color < 0 && emb < 0 { s = 0 } else if color < 0 { s = emb } else if emb < 0 { s = color } else { s = emb * 0.6 + color * 0.4 }
        if live.shape > 0 && p.shape > 0 && s > 0 {
            let d = (live.shape - p.shape) / 0.25
            s = s * 0.93 + 0.07 * exp(-d * d)
        }
        return s
    }

    /// Kept for older callers: colours and whole-body feature print only.
    public static func score(liveColor: [Float]?, liveEmb: [Float]?, _ p: Profile) -> Float {
        score(Sample(color: liveColor, emb: liveEmb), p)
    }
}

/// Match-start training: for each player, how alike the others look to their scan sets where their scale starts,
/// and how alike they look to themselves sets its length. Same rules as Android's Trainer.
public enum Trainer {
    static func spaced<T>(_ l: [T], _ n: Int) -> [(Int, T)] {
        if l.count <= n { return Array(l.enumerated()).map { ($0.offset, $0.element) } }
        return (0..<n).map { let i = $0 * l.count / n; return (i, l[i]) }
    }

    static func stats(_ v: [Float]) -> (Float, Float) {
        if v.isEmpty { return (-1, 0) }
        let m = v.reduce(0, +) / Float(v.count)
        let sd = (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(v.count)).squareRoot()
        return (m, sd)
    }

    static func gallery(_ p: Profile, _ kind: Int) -> [[Float]] {
        switch kind { case 0: return p.appleEmbs; case 1: return p.appleTorso; case 2: return p.appleLegs; default: return p.colors }
    }

    public static func train(_ profiles: [Int: Profile], progress: (Float) -> Void = { _ in }) -> [Int: Calib] {
        var out: [Int: Calib] = [:]
        let ids = Array(profiles.keys).sorted()
        for (n, id) in ids.enumerated() {
            let p = profiles[id]!
            var c = Calib.standard
            for kind in 0...3 {
                let own = gallery(p, kind)
                if own.count < 2 { continue }
                var others: [Float] = []
                for qid in ids where qid != id {
                    for (_, v) in spaced(gallery(profiles[qid]!, kind), 10) {
                        let r = kind < 3 ? Matcher.rawEmb(v, own) : Matcher.rawColor(v, own)
                        if r > -1 { others.append(r) }
                    }
                }
                let selfScores = spaced(own, 10).map { kind < 3 ? Matcher.rawEmb($0.1, own, skip: $0.0) : Matcher.rawColor($0.1, own, skip: $0.0) }
                    .filter { $0 > -1 }
                let (om, osd) = stats(others), (sm, _) = stats(selfScores)
                if om < 0 || sm < 0 { continue }   // nobody to compare with: keep the default scale
                let b = max(0.2, min(0.92, om + osd))
                c.base[kind] = b
                // a live sighting never looks as much like the scan as the scan looks like itself: reach 70% of the way
                c.span[kind] = max(kind < 3 ? 0.05 : 0.04, min(0.5, (sm - b) * 0.7))
            }
            out[id] = c
            progress(Float(n + 1) / Float(max(1, ids.count)))
        }
        return out
    }
}

/// Smooths per-player scores over frames and decides who is under the crosshair (Android 0.11 updateIdentity).
public final class IdentityTracker {
    private var ema: [Int: Float] = [:]
    private var trackCenterX: Float = -1
    private var lastBodyAt: Int64 = 0
    private var sureFrames = 0
    private var lastLearnAt: Int64 = 0
    public private(set) var targetId = -1
    public var calib: [Int: Calib] = [:]
    public private(set) var memory: [Int: LiveMemory] = [:]
    /// When the scope zoom last changed: a jump in the picture then is the zoom, not a new person.
    public var zoomChangedAt: Int64 = 0
    public init() {}

    public func reset() { ema.removeAll(); targetId = -1; sureFrames = 0 }
    public func forgetLearning() { memory.removeAll() }

    public func update(bodyCenterX: Float?, sample: Sample, at t: Int64,
                       profiles: [Int: Profile], present: Set<Int>, me: Int) {
        guard let cx = bodyCenterX else {
            if t - lastBodyAt > 900 { reset() }
            return
        }
        if trackCenterX >= 0 && abs(cx - trackCenterX) > 0.3 && t - zoomChangedAt > 700 { ema.removeAll(); sureFrames = 0 }
        trackCenterX = cx; lastBodyAt = t
        if sample.color != nil || sample.emb != nil || sample.torso != nil || sample.legs != nil {
            for (id, prof) in profiles where id != me {
                let s = Matcher.score(sample, prof, calib[id] ?? .standard, memory: memory[id] ?? LiveMemory())
                ema[id] = ema[id].map { $0 * 0.6 + s * 0.4 } ?? s
            }
        }
        let sorted = ema.filter { present.contains($0.key) }.sorted { $0.value > $1.value }
        guard let best = sorted.first else { targetId = -1; sureFrames = 0; return }
        let second = sorted.count > 1 ? sorted[1].value : 0
        let alone = sorted.count == 1
        var id = best.value >= (alone ? 0.40 : 0.48) && (alone || best.value - second >= 0.07) ? best.key : -1
        // hold the lock through a bad frame or two (a turn, a blur, a scope change) while they still look roughly right
        let held = targetId
        if id == -1 && held != -1 {
            let hs = ema[held] ?? 0
            if hs >= 0.30 && (best.key == held || best.value - hs < 0.10) { id = held }
        }
        targetId = id
        // keep learning: a sighting we are very sure of is remembered, so the player stays known as the light changes
        let sure = id != -1 && best.key == id && best.value >= (alone ? 0.72 : 0.66) && (alone || best.value - second >= 0.18)
        sureFrames = sure ? sureFrames + 1 : 0
        if sureFrames >= 4 && t - lastLearnAt > 1500 {
            memory[id, default: LiveMemory()].learn(sample)
            lastLearnAt = t
        }
    }

    /// Older call shape.
    public func update(bodyCenterX: Float?, color: [Float]?, emb: [Float]?, at t: Int64,
                       profiles: [Int: Profile], present: Set<Int>, me: Int) {
        update(bodyCenterX: bodyCenterX, sample: Sample(color: color, emb: emb), at: t, profiles: profiles, present: present, me: me)
    }
}

/// Picture changes that teach the recognition what a player looks like in conditions the scan never saw.
public enum Augment {
    public static let variants = 5

    public static func variant(_ src: RGBAImage, _ v: Int) -> RGBAImage {
        switch v {
        case 0: return far(src, 22)
        case 1: return far(src, 11)
        case 2: return tint(src, 0.62, 0.55, 0.45)     // dim and warm: indoors, evening
        case 3: return tint(src, 1.25, 1.32, 1.45)     // bright and cool: open shade, overcast sky
        default: return phone(src)                     // playing: both hands hold a phone in front of the face
        }
    }

    /// Bilinear resize.
    public static func resize(_ s: RGBAImage, _ w: Int, _ h: Int) -> RGBAImage {
        var out = [UInt8](repeating: 255, count: w * h * 4)
        let sx = Float(s.width) / Float(w), sy = Float(s.height) / Float(h)
        for y in 0..<h {
            let fy = max(0, (Float(y) + 0.5) * sy - 0.5)
            let y0 = min(s.height - 1, Int(fy)), y1 = min(s.height - 1, y0 + 1), ty = fy - Float(y0)
            for x in 0..<w {
                let fx = max(0, (Float(x) + 0.5) * sx - 0.5)
                let x0 = min(s.width - 1, Int(fx)), x1 = min(s.width - 1, x0 + 1), tx = fx - Float(x0)
                for c in 0..<3 {
                    let a = Float(s.bytes[(y0 * s.width + x0) * 4 + c]), b = Float(s.bytes[(y0 * s.width + x1) * 4 + c])
                    let d = Float(s.bytes[(y1 * s.width + x0) * 4 + c]), e = Float(s.bytes[(y1 * s.width + x1) * 4 + c])
                    let v = (a * (1 - tx) + b * tx) * (1 - ty) + (d * (1 - tx) + e * tx) * ty
                    out[(y * w + x) * 4 + c] = UInt8(max(0, min(255, v.rounded())))
                }
            }
        }
        return RGBAImage(width: w, height: h, bytes: out)
    }

    /// Seen from far away: few pixels, then enlarged as the camera crop would be.
    static func far(_ s: RGBAImage, _ px: Int) -> RGBAImage {
        let sw = min(px, s.width), sh = max(2, s.height * sw / max(1, s.width))
        return resize(resize(s, sw, sh), s.width, s.height)
    }

    static func tint(_ s: RGBAImage, _ r: Float, _ g: Float, _ b: Float) -> RGBAImage {
        var out = s.bytes
        let k = [r, g, b]
        for i in stride(from: 0, to: out.count, by: 4) {
            for c in 0..<3 { out[i + c] = UInt8(min(255, Float(out[i + c]) * k[c])) }
        }
        return RGBAImage(width: s.width, height: s.height, bytes: out)
    }

    /// A dark phone over the face and two forearms rising to it, in the picture's own colour at chest height.
    static func phone(_ s: RGBAImage) -> RGBAImage {
        let w = Float(s.width), h = Float(s.height)
        var out = s.bytes
        let (ar, ag, ab) = s.pixel(s.width / 2, min(s.height - 1, Int(h * 0.38)))
        func put(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
            guard x >= 0, y >= 0, x < s.width, y < s.height else { return }
            let i = (y * s.width + x) * 4
            out[i] = c.0; out[i + 1] = c.1; out[i + 2] = c.2
        }
        // forearms: thick round-capped lines
        let half = w * 0.13 / 2
        for (x0, y0, x1, y1) in [(w * 0.16, h * 0.34, w * 0.30, h * 0.14), (w * 0.84, h * 0.34, w * 0.70, h * 0.14)] {
            let minX = Int(min(x0, x1) - half), maxX = Int(max(x0, x1) + half)
            let minY = Int(min(y0, y1) - half), maxY = Int(max(y0, y1) + half)
            let dx = x1 - x0, dy = y1 - y0, len2 = max(1e-3, dx * dx + dy * dy)
            for y in minY...maxY { for x in minX...maxX {
                let px = Float(x) + 0.5, py = Float(y) + 0.5
                let t = max(0, min(1, ((px - x0) * dx + (py - y0) * dy) / len2))
                let qx = x0 + t * dx - px, qy = y0 + t * dy - py
                if qx * qx + qy * qy <= half * half { put(x, y, (ar, ag, ab)) }
            } }
        }
        // the phone, drawn last so it sits in front of the hands
        for y in Int(h * 0.05)..<Int(h * 0.20) { for x in Int(w * 0.24)..<Int(w * 0.76) { put(x, y, (24, 24, 28)) } }
        return RGBAImage(width: s.width, height: s.height, bytes: out)
    }

    /// `n` evenly spaced items, as Android picks the 12 scan thumbnails.
    public static func spaced<T>(_ l: [T], _ n: Int) -> [T] {
        if l.count <= n { return l }
        return (0..<n).map { l[$0 * l.count / n] }
    }
}
