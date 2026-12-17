import ARKit
import CoreImage
import Vision

/// What the camera sees in one analysed frame, in upright image pixels (top-left origin) of the whole picture.
struct Detection {
    let imageW: Int
    let imageH: Int
    let body: Rect?            // whole detected person
    let signature: [Float]?    // clothing-colour fingerprint (Android-compatible), light-corrected
    let fullBody: Bool         // shoulders, hips and a knee clearly visible
    let timestamp: Int64
    let luma: Float
    let embedding: [Float]?    // Apple Vision feature print of the whole person
    var torsoEmb: [Float]? = nil
    var legsEmb: [Float]? = nil
    var shape: Float = 0       // torso length / upper-leg length, 0 when unknown
    var thumb: RGBAImage? = nil   // small picture of the person, while scanning, for the zoom and light training
    var searchScale = 0        // which crop found the person: 0 wide, 1 = 2x, 2 = 4x around the crosshair

    var sample: Sample { Sample(color: signature, emb: embedding, torso: torsoEmb, legs: legsEmb, shape: shape) }
}

/// Runs Apple's on-device body pose model on ARKit camera frames on a background queue, a few times a second.
/// In a match it hunts for the person under the crosshair in a centre strip, then in 2x and 4x crops around
/// the crosshair, so a far or scoped-in player is still big enough to find and recognise (Android 0.11 rules).
final class VisionTracker {
    private let q = DispatchQueue(label: "prism.vision", qos: .userInitiated)
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var busy = false
    private var lastRun: TimeInterval = 0
    var interval: TimeInterval = 0.12
    var wantEmbedding = true
    /// Match play: zoom the search in and out around the crosshair.
    var search = false
    /// Scanning: attach a small picture of the person to each full-body detection.
    var wantThumbs = false
    var onDetection: (Detection) -> Void = { _ in }
    private let analysisWidth = 1280
    private var scale = 0

    /// Feed every ARFrame; frames are skipped while the previous one is still being analysed.
    func process(_ frame: ARFrame) {
        guard !busy, frame.timestamp - lastRun >= interval else { return }
        busy = true
        lastRun = frame.timestamp
        let buffer = frame.capturedImage
        q.async { [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            if let d = self.analyse(buffer) { DispatchQueue.main.async { self.onDetection(d) } }
        }
    }

    private func analyse(_ pb: CVPixelBuffer) -> Detection? {
        // The app runs in landscape-right only, which is the camera sensor's native orientation: no rotation needed.
        let full = CIImage(cvPixelBuffer: pb)
        let fw = full.extent.width, fh = full.extent.height
        let s = CGFloat(analysisWidth) / fw
        let small = full.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let w = Int(small.extent.width.rounded()), h = Int(small.extent.height.rounded())
        guard w > 16, h > 16 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { ptr in
            ci.render(small, toBitmap: ptr.baseAddress!, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        let img = RGBAImage(width: w, height: h, bytes: bytes)

        // scene brightness and light colour, from a sparse grid
        var rs: Float = 0, gs: Float = 0, bs: Float = 0, n: Float = 0
        let gx = max(1, w / 16), gy = max(1, h / 12)
        for y in stride(from: 0, to: h, by: gy) {
            for x in stride(from: 0, to: w, by: gx) {
                let (r, g, b) = img.pixel(x, y)
                rs += Float(r); gs += Float(g); bs += Float(b); n += 1
            }
        }
        if n > 0 { rs /= n; gs /= n; bs /= n }
        let luma = (rs * 0.3 + gs * 0.59 + bs * 0.11) / 255
        let gain = Signature.lightGain(rs, gs, bs)

        // Where to look, as fractions of the picture (top-left origin).
        if !search { scale = 0 }
        let sc = scale
        let crop: CGRect
        if sc == 0 {
            let off: CGFloat = search ? 0.22 : 0   // centre strip, so the person under the crosshair wins
            crop = CGRect(x: off, y: 0, width: 1 - 2 * off, height: 1)
        } else {
            let f: CGFloat = sc == 1 ? 0.5 : 0.25
            crop = CGRect(x: (1 - f) / 2, y: (1 - f) / 2, width: f, height: f)
        }
        // the crop of the full-resolution camera picture (CoreImage has a bottom-left origin)
        let cropPx = CGRect(x: crop.minX * fw, y: (1 - crop.maxY) * fh, width: crop.width * fw, height: crop.height * fh)
        let cropImage = full.cropped(to: cropPx).transformed(by: CGAffineTransform(translationX: -cropPx.minX, y: -cropPx.minY))
        let handler = VNImageRequestHandler(ciImage: cropImage, orientation: .up, options: [:])
        let pose = VNDetectHumanBodyPoseRequest()
        try? handler.perform([pose])

        // crop-normalised Vision point (bottom-left origin) to analysis-image pixels (top-left origin)
        func toImage(_ p: CGPoint) -> SIMD2<Float> {
            SIMD2(Float(crop.minX + p.x * crop.width) * Float(w), Float(crop.minY + (1 - p.y) * crop.height) * Float(h))
        }
        let cropW = Float(crop.width) * Float(w), cropH = Float(crop.height) * Float(h)
        let cropL = Float(crop.minX) * Float(w), cropT = Float(crop.minY) * Float(h)

        var body: Rect? = nil
        var sig: [Float]? = nil
        var fullBody = false
        var torsoBox: Rect? = nil, legsBox: Rect? = nil, shape: Float = 0
        // the person nearest the crosshair
        let people = (pose.results ?? []).compactMap { obs -> ([VNHumanBodyPoseObservation.JointName: VNRecognizedPoint], Float)? in
            guard let pts = try? obs.recognizedPoints(.all) else { return nil }
            let good = pts.values.filter { $0.confidence > 0.35 }
            guard good.count >= 4 else { return nil }
            let cx = good.map { Float($0.location.x) }.reduce(0, +) / Float(good.count)
            let cy = good.map { Float(1 - $0.location.y) }.reduce(0, +) / Float(good.count)
            return (pts, abs(cx - 0.5) + abs(cy - 0.5) * 0.3)
        }.sorted { $0.1 < $1.1 }
        if let pts = people.first?.0 {
            func px(_ j: VNHumanBodyPoseObservation.JointName, _ minConf: Float = 0.3) -> SIMD2<Float>? {
                guard let p = pts[j], p.confidence > minConf else { return nil }
                return toImage(p.location)
            }
            var l = Float.greatestFiniteMagnitude, t = l, r = -l, b = -l
            for p in pts.values where p.confidence > 0.35 {
                let v = toImage(p.location)
                l = min(l, v.x); r = max(r, v.x); t = min(t, v.y); b = max(b, v.y)
            }
            let padX = (r - l) * 0.18, padY = (b - t) * 0.08
            body = Rect(l - padX, t - padY - (b - t) * 0.06, r + padX, b + padY)
            let joints = BodyJoints(leftShoulder: px(.leftShoulder), rightShoulder: px(.rightShoulder), leftHip: px(.leftHip),
                                    rightHip: px(.rightHip), leftKnee: px(.leftKnee), rightKnee: px(.rightKnee))
            sig = Signature.from(img, joints, gain: gain)
            fullBody = px(.leftShoulder, 0.6) != nil && px(.rightShoulder, 0.6) != nil && px(.leftHip, 0.6) != nil
                && px(.rightHip, 0.6) != nil && (px(.leftKnee, 0.6) != nil || px(.rightKnee, 0.6) != nil)
            // body parts: torso (shoulders to hips) and legs (hips to ankles, or knees when the feet are out of view)
            if let ls = px(.leftShoulder, 0.5), let rsh = px(.rightShoulder, 0.5), let lh = px(.leftHip, 0.5), let rh = px(.rightHip, 0.5) {
                let top = min(ls.y, rsh.y), bot = max(lh.y, rh.y)
                let half = max(max(abs(ls.x - rsh.x), abs(lh.x - rh.x)) * 0.65, (bot - top) * 0.28)
                let cx = (ls.x + rsh.x + lh.x + rh.x) / 4
                if bot - top > 10 { torsoBox = Rect(cx - half, top, cx + half, bot) }
                let knees = [px(.leftKnee, 0.5), px(.rightKnee, 0.5)].compactMap { $0 }
                let ankles = [px(.leftAnkle, 0.5), px(.rightAnkle, 0.5)].compactMap { $0 }
                if let footY = (ankles.isEmpty ? knees : ankles).map({ $0.y }).max(), footY - bot > 10 {
                    let hx = (lh.x + rh.x) / 2
                    let lhalf = max(abs(lh.x - rh.x) * 0.9, (footY - bot) * 0.22)
                    legsBox = Rect(hx - lhalf, bot, hx + lhalf, footY)
                }
                if !knees.isEmpty {
                    let kneeY = knees.map { $0.y }.reduce(0, +) / Float(knees.count)
                    if kneeY - bot > 6 { shape = max(0.4, min(3, (bot - top) / (kneeY - bot))) }
                }
            }
        }

        // feature prints of a box given in analysis-image pixels
        func featurePrint(_ r: Rect?, minSide: Float) -> [Float]? {
            guard wantEmbedding, let r else { return nil }
            let l = max(cropL, r.left), rr = min(cropL + cropW, r.right)
            let t = max(cropT, r.top), b = min(cropT + cropH, r.bottom)
            guard rr - l >= minSide, b - t >= minSide else { return nil }
            let fp = VNGenerateImageFeaturePrintRequest()
            // Vision's region of interest is normalised to the crop, with a bottom-left origin
            fp.regionOfInterest = CGRect(x: CGFloat((l - cropL) / cropW), y: CGFloat(1 - (b - cropT) / cropH),
                                         width: CGFloat((rr - l) / cropW), height: CGFloat((b - t) / cropH))
            try? handler.perform([fp])
            guard let o = fp.results?.first, o.elementType == .float else { return nil }
            return o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(o.elementCount)) }
        }
        // the analysis picture is smaller than the crop's camera pixels, so minimum sizes are in analysis pixels
        let emb = featurePrint(body, minSide: 12)
        let torsoEmb = featurePrint(torsoBox, minSide: 10)
        let legsEmb = featurePrint(legsBox, minSide: 10)

        var thumb: RGBAImage? = nil
        if wantThumbs, fullBody, let bb = body {
            thumb = Self.cut(img, bb, maxHeight: 192)
        }

        // choose the crop for the next frame
        if search {
            if let bb = body {
                let frac = bb.height / cropH
                let cut = bb.top <= cropT + 1 || bb.bottom >= cropT + cropH - 1 || bb.left <= cropL + 1 || bb.right >= cropL + cropW - 1
                if sc > 0 && (frac > 0.92 || cut) { scale = sc - 1 }        // too big for this crop: widen
                else if sc < 2 && frac < 0.34 { scale = sc + 1 }            // small: zoom in for more detail
            } else {
                scale = (sc + 1) % 3                                        // nothing here: try the next zoom
            }
        }

        return Detection(imageW: w, imageH: h, body: body, signature: sig, fullBody: fullBody,
                         timestamp: nowMs(), luma: n > 0 ? luma : 0.5, embedding: emb,
                         torsoEmb: torsoEmb, legsEmb: legsEmb, shape: shape, thumb: thumb, searchScale: sc)
    }

    /// The part of `img` inside `r`, scaled down to at most `maxHeight` rows.
    static func cut(_ img: RGBAImage, _ r: Rect, maxHeight: Int) -> RGBAImage? {
        let l = max(0, min(img.width - 2, Int(r.left))), rr = max(l + 1, min(img.width, Int(r.right)))
        let t = max(0, min(img.height - 2, Int(r.top))), b = max(t + 1, min(img.height, Int(r.bottom)))
        let cw = rr - l, ch = b - t
        guard cw >= 12, ch >= 24 else { return nil }
        var px = [UInt8](repeating: 0, count: cw * ch * 4)
        for y in 0..<ch {
            let src = ((t + y) * img.width + l) * 4
            for i in 0..<(cw * 4) { px[y * cw * 4 + i] = img.bytes[src + i] }
        }
        let part = RGBAImage(width: cw, height: ch, bytes: px)
        let th = min(maxHeight, ch), tw = max(16, cw * th / ch)
        return th == ch ? part : Augment.resize(part, tw, th)
    }

    /// Zoom and lighting training: the feature print of every "what if" copy of every scan picture.
    func augment(_ thumbs: [RGBAImage], progress: @escaping (Float) -> Void, done: @escaping ([[Float]]) -> Void) {
        q.async {
            var out: [[Float]] = []
            let total = max(1, thumbs.count * Augment.variants)
            var k = 0
            for t in thumbs {
                for v in 0..<Augment.variants {
                    if let cg = Self.cgImage(Augment.variant(t, v)) {
                        let fp = VNGenerateImageFeaturePrintRequest()
                        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([fp])
                        if let o = fp.results?.first, o.elementType == .float {
                            out.append(o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(o.elementCount)) })
                        }
                    }
                    k += 1
                    let f = Float(k) / Float(total)
                    DispatchQueue.main.async { progress(f) }
                }
            }
            DispatchQueue.main.async { done(out) }
        }
    }

    static func cgImage(_ i: RGBAImage) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(i.bytes) as CFData) else { return nil }
        return CGImage(width: i.width, height: i.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: i.width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
