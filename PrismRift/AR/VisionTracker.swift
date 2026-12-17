import ARKit
import CoreImage
import Vision

/// What the camera sees in one analysed frame, in upright image pixels (top-left origin).
struct Detection {
    let imageW: Int
    let imageH: Int
    let body: Rect?            // whole detected person
    let signature: [Float]?    // clothing-colour fingerprint (Android-compatible)
    let fullBody: Bool         // shoulders, hips and a knee clearly visible
    let timestamp: Int64
    let luma: Float
    let embedding: [Float]?    // Apple Vision feature print of the person
}

/// Runs Apple's on-device body pose model on ARKit camera frames on a background queue,
/// a few times a second, and reads the clothing colours of the person nearest the crosshair.
final class VisionTracker {
    private let q = DispatchQueue(label: "prism.vision", qos: .userInitiated)
    private let ci = CIContext(options: [.useSoftwareRenderer: false])
    private var busy = false
    private var lastRun: TimeInterval = 0
    var interval: TimeInterval = 0.12
    var wantEmbedding = true
    var onDetection: (Detection) -> Void = { _ in }
    private let analysisWidth = 480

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
        let s = CGFloat(analysisWidth) / full.extent.width
        let small = full.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let w = Int(small.extent.width.rounded()), h = Int(small.extent.height.rounded())
        guard w > 16, h > 16 else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { ptr in
            ci.render(small, toBitmap: ptr.baseAddress!, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                      format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        let img = RGBAImage(width: w, height: h, bytes: bytes)

        let pose = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pb, orientation: .up, options: [:])
        try? handler.perform([pose])

        var body: Rect? = nil
        var sig: [Float]? = nil
        var fullBody = false
        // pick the person nearest the centre of the picture (the crosshair)
        let people = (pose.results ?? []).compactMap { obs -> (VNHumanBodyPoseObservation, [VNHumanBodyPoseObservation.JointName: VNRecognizedPoint], Float)? in
            guard let pts = try? obs.recognizedPoints(.all) else { return nil }
            let good = pts.values.filter { $0.confidence > 0.35 }
            guard good.count >= 4 else { return nil }
            let cx = good.map { Float($0.location.x) }.reduce(0, +) / Float(good.count)
            let cy = good.map { Float(1 - $0.location.y) }.reduce(0, +) / Float(good.count)
            return (obs, pts, abs(cx - 0.5) + abs(cy - 0.5) * 0.3)
        }.sorted { $0.2 < $1.2 }
        if let nearest = people.first {
            let pts = nearest.1
            func px(_ n: VNHumanBodyPoseObservation.JointName, _ minConf: Float = 0.3) -> SIMD2<Float>? {
                guard let p = pts[n], p.confidence > minConf else { return nil }
                return SIMD2(Float(p.location.x) * Float(w), Float(1 - p.location.y) * Float(h))
            }
            let good = pts.values.filter { $0.confidence > 0.35 }
            var l = Float.greatestFiniteMagnitude, t = l, r = -l, b = -l
            for p in good {
                let x = Float(p.location.x) * Float(w), y = Float(1 - p.location.y) * Float(h)
                l = min(l, x); r = max(r, x); t = min(t, y); b = max(b, y)
            }
            let padX = (r - l) * 0.18, padY = (b - t) * 0.08
            body = Rect(l - padX, t - padY - (b - t) * 0.06, r + padX, b + padY)
            let joints = BodyJoints(leftShoulder: px(.leftShoulder), rightShoulder: px(.rightShoulder), leftHip: px(.leftHip),
                                    rightHip: px(.rightHip), leftKnee: px(.leftKnee), rightKnee: px(.rightKnee))
            sig = Signature.from(img, joints)
            fullBody = px(.leftShoulder, 0.6) != nil && px(.rightShoulder, 0.6) != nil && px(.leftHip, 0.6) != nil
                && px(.rightHip, 0.6) != nil && (px(.leftKnee, 0.6) != nil || px(.rightKnee, 0.6) != nil)
        }

        var emb: [Float]? = nil
        if wantEmbedding, let bb = body {
            let nx = max(0, bb.left / Float(w)), nr = min(1, bb.right / Float(w))
            let ny = max(0, bb.top / Float(h)), nb = min(1, bb.bottom / Float(h))
            if (nr - nx) * Float(w) >= 24 && (nb - ny) * Float(h) >= 24 {
                let fp = VNGenerateImageFeaturePrintRequest()
                // Vision's region of interest has a bottom-left origin
                fp.regionOfInterest = CGRect(x: CGFloat(nx), y: CGFloat(1 - nb), width: CGFloat(nr - nx), height: CGFloat(nb - ny))
                try? handler.perform([fp])
                if let o = fp.results?.first as? VNFeaturePrintObservation, o.elementType == .float {
                    emb = o.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(o.elementCount)) }
                }
            }
        }

        var lsum: Float = 0, n = 0
        let sx = max(1, w / 16), sy = max(1, h / 12)
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let (r, g, b) = img.pixel(x, y)
                lsum += (Float(r) * 0.3 + Float(g) * 0.59 + Float(b) * 0.11) / 255
                n += 1; x += sx
            }
            y += sy
        }
        return Detection(imageW: w, imageH: h, body: body, signature: sig, fullBody: fullBody,
                         timestamp: nowMs(), luma: n > 0 ? lsum / Float(n) : 0.5, embedding: emb)
    }
}
