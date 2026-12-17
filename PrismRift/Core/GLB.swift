import Foundation

/// Minimal binary glTF 2.0 reader for the game's own models: float positions and normals, optional
/// indices, node translation/rotation/scale or matrix, PBR base colour / metallic / roughness factors,
/// TEXCOORD_0 and an embedded base colour image.
public struct GLBModel {
    public struct Part {
        public var positions: [V3]
        public var normals: [V3]
        public var indices: [UInt32]
        public var color: SIMD4<Float>
        public var metallic: Float
        public var roughness: Float
        /// TEXCOORD_0 (glTF convention: v grows downward), empty when the part has none.
        public var uvs: [SIMD2<Float>] = []
        /// Encoded PNG/JPEG bytes of the base colour texture, when the material has one embedded.
        public var baseColorImage: Data? = nil
    }
    public var parts: [Part]
    public var boundsMin: V3
    public var boundsMax: V3

    public enum Failure: Error { case notGLB, badJSON, badAccessor }

    public static func parse(_ data: Data) throws -> GLBModel {
        let b = [UInt8](data)
        func u32(_ o: Int) -> Int { Int(UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24) }
        guard b.count >= 20, u32(0) == 0x46546C67 else { throw Failure.notGLB }
        let jsonLen = u32(12)
        guard u32(16) == 0x4E4F534A, 20 + jsonLen <= b.count,
              let j = try JSONSerialization.jsonObject(with: Data(b[20..<(20 + jsonLen)])) as? JSON else { throw Failure.badJSON }
        var binStart = 20 + jsonLen
        var bin: ArraySlice<UInt8> = []
        if binStart + 8 <= b.count {
            let len = u32(binStart)
            binStart += 8
            bin = b[binStart..<min(b.count, binStart + len)]
        }
        let accessors = j.arr("accessors").compactMap { $0 as? JSON }
        let views = j.arr("bufferViews").compactMap { $0 as? JSON }
        let materials = j.arr("materials").compactMap { $0 as? JSON }
        let meshes = j.arr("meshes").compactMap { $0 as? JSON }
        let nodes = j.arr("nodes").compactMap { $0 as? JSON }
        let textures = j.arr("textures").compactMap { $0 as? JSON }
        let images = j.arr("images").compactMap { $0 as? JSON }

        func imageData(_ textureIndex: Int) -> Data? {
            guard let t = textures[safe: textureIndex], let img = images[safe: t.int("source", -1)],
                  let v = views[safe: img.int("bufferView", -1)] else { return nil }
            let start = bin.startIndex + v.int("byteOffset"), end = start + v.int("byteLength")
            guard end <= bin.endIndex, start < end else { return nil }
            return Data(bin[start..<end])
        }

        func floats(_ ai: Int, _ comps: Int) throws -> [Float] {
            guard ai < accessors.count else { throw Failure.badAccessor }
            let a = accessors[ai]
            guard a.int("componentType") == 5126, let v = views[safe: a.int("bufferView")] else { throw Failure.badAccessor }
            let count = a.int("count")
            let stride = v.int("byteStride", comps * 4) == 0 ? comps * 4 : v.int("byteStride", comps * 4)
            let base = bin.startIndex + v.int("byteOffset") + a.int("byteOffset")
            var out = [Float](); out.reserveCapacity(count * comps)
            for i in 0..<count {
                for c in 0..<comps {
                    let o = base + i * stride + c * 4
                    guard o + 3 < bin.endIndex else { throw Failure.badAccessor }
                    let bits = UInt32(bin[o]) | UInt32(bin[o + 1]) << 8 | UInt32(bin[o + 2]) << 16 | UInt32(bin[o + 3]) << 24
                    out.append(Float(bitPattern: bits))
                }
            }
            return out
        }
        func ints(_ ai: Int) throws -> [UInt32] {
            guard ai < accessors.count else { throw Failure.badAccessor }
            let a = accessors[ai]
            guard let v = views[safe: a.int("bufferView")] else { throw Failure.badAccessor }
            let ct = a.int("componentType"), count = a.int("count")
            let size = ct == 5125 ? 4 : (ct == 5123 ? 2 : 1)
            let base = bin.startIndex + v.int("byteOffset") + a.int("byteOffset")
            guard base + count * size <= bin.endIndex else { throw Failure.badAccessor }
            return (0..<count).map { i in
                let o = base + i * size
                switch size {
                case 4: return UInt32(bin[o]) | UInt32(bin[o + 1]) << 8 | UInt32(bin[o + 2]) << 16 | UInt32(bin[o + 3]) << 24
                case 2: return UInt32(bin[o]) | UInt32(bin[o + 1]) << 8
                default: return UInt32(bin[o])
                }
            }
        }

        var parts: [Part] = []
        var lo = V3(repeating: .greatestFiniteMagnitude), hi = V3(repeating: -.greatestFiniteMagnitude)
        for n in nodes {
            guard let mi = n["mesh"] as? NSNumber, let mesh = meshes[safe: mi.intValue] else { continue }
            let m = nodeMatrix(n)
            for prim in mesh.arr("primitives").compactMap({ $0 as? JSON }) {
                if prim.int("mode", 4) != 4 { continue }   // triangles only
                guard let attrs = prim.obj("attributes"), let pa = attrs["POSITION"] as? NSNumber else { continue }
                let p = try floats(pa.intValue, 3)
                let nrm = try (attrs["NORMAL"] as? NSNumber).map { try floats($0.intValue, 3) }
                var pos: [V3] = [], nor: [V3] = []
                for i in 0..<(p.count / 3) {
                    let v = transform(m, V3(p[i * 3], p[i * 3 + 1], p[i * 3 + 2]), 1)
                    pos.append(v); lo = pointwiseMin(lo, v); hi = pointwiseMax(hi, v)
                    if let nn = nrm, nn.count >= i * 3 + 3 { nor.append(norm3(transform(m, V3(nn[i * 3], nn[i * 3 + 1], nn[i * 3 + 2]), 0))) }
                }
                let idx = try (prim["indices"] as? NSNumber).map { try ints($0.intValue) } ?? (0..<UInt32(pos.count)).map { $0 }
                var uvs: [SIMD2<Float>] = []
                if let ta = attrs["TEXCOORD_0"] as? NSNumber {
                    let t = try floats(ta.intValue, 2)
                    if t.count == pos.count * 2 { uvs = (0..<pos.count).map { SIMD2(t[$0 * 2], t[$0 * 2 + 1]) } }
                }
                var texture: Data? = nil
                var color = SIMD4<Float>(0.8, 0.8, 0.8, 1), metal: Float = 0, rough: Float = 0.6
                if let mat = materials[safe: prim.int("material", -1)], let pbr = mat.obj("pbrMetallicRoughness") {
                    let f = pbr.arr("baseColorFactor").compactMap { ($0 as? NSNumber)?.floatValue }
                    if f.count == 4 { color = SIMD4(f[0], f[1], f[2], f[3]) }
                    metal = (pbr["metallicFactor"] as? NSNumber)?.floatValue ?? 1
                    rough = (pbr["roughnessFactor"] as? NSNumber)?.floatValue ?? 1
                    if let bt = pbr.obj("baseColorTexture"), !uvs.isEmpty { texture = imageData(bt.int("index", -1)) }
                }
                if nor.count != pos.count { nor = flatNormals(pos, idx) }
                parts.append(Part(positions: pos, normals: nor, indices: idx, color: color, metallic: metal, roughness: rough,
                                  uvs: uvs, baseColorImage: texture))
            }
        }
        if parts.isEmpty { lo = V3(0, 0, 0); hi = V3(0, 0, 0) }
        return GLBModel(parts: parts, boundsMin: lo, boundsMax: hi)
    }

    /// Column-major 4x4 from a node's matrix, or from translation * rotation * scale.
    static func nodeMatrix(_ n: JSON) -> [Float] {
        let mat = n.arr("matrix").compactMap { ($0 as? NSNumber)?.floatValue }
        if mat.count == 16 { return mat }
        let t = n.arr("translation").compactMap { ($0 as? NSNumber)?.floatValue }
        let r = n.arr("rotation").compactMap { ($0 as? NSNumber)?.floatValue }
        let s = n.arr("scale").compactMap { ($0 as? NSNumber)?.floatValue }
        let (x, y, z, w) = r.count == 4 ? (r[0], r[1], r[2], r[3]) : (0, 0, 0, 1)
        let sx = s.count == 3 ? s[0] : 1, sy = s.count == 3 ? s[1] : 1, sz = s.count == 3 ? s[2] : 1
        return [
            (1 - 2 * (y * y + z * z)) * sx, (2 * (x * y + z * w)) * sx, (2 * (x * z - y * w)) * sx, 0,
            (2 * (x * y - z * w)) * sy, (1 - 2 * (x * x + z * z)) * sy, (2 * (y * z + x * w)) * sy, 0,
            (2 * (x * z + y * w)) * sz, (2 * (y * z - x * w)) * sz, (1 - 2 * (x * x + y * y)) * sz, 0,
            t.count == 3 ? t[0] : 0, t.count == 3 ? t[1] : 0, t.count == 3 ? t[2] : 0, 1,
        ]
    }

    static func transform(_ m: [Float], _ v: V3, _ w: Float) -> V3 {
        V3(m[0] * v.x + m[4] * v.y + m[8] * v.z + m[12] * w,
           m[1] * v.x + m[5] * v.y + m[9] * v.z + m[13] * w,
           m[2] * v.x + m[6] * v.y + m[10] * v.z + m[14] * w)
    }

    static func flatNormals(_ p: [V3], _ idx: [UInt32]) -> [V3] {
        var n = [V3](repeating: V3(0, 0, 0), count: p.count)
        var i = 0
        while i + 2 < idx.count {
            let a = Int(idx[i]), b = Int(idx[i + 1]), c = Int(idx[i + 2])
            let f = cross3(p[b] - p[a], p[c] - p[a])
            n[a] += f; n[b] += f; n[c] += f
            i += 3
        }
        return n.map { norm3($0) }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
