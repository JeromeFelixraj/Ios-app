import RealityKit
import UIKit

/// Loads the game's GLB models once and hands out clones.
@MainActor
final class ModelLibrary {
    static let shared = ModelLibrary()
    private var cache: [String: ModelEntity] = [:]
    private(set) var bounds: [String: (V3, V3)] = [:]

    func entity(_ name: String) -> ModelEntity {
        if let e = cache[name] { return e.clone(recursive: true) }
        let e = load(name)
        cache[name] = e
        return e.clone(recursive: true)
    }

    private func load(_ name: String) -> ModelEntity {
        guard let url = Bundle.main.url(forResource: name, withExtension: "glb", subdirectory: "Models")
                ?? Bundle.main.url(forResource: name, withExtension: "glb"),
              let data = try? Data(contentsOf: url),
              let model = try? GLBModel.parse(data), !model.parts.isEmpty else {
            return ModelEntity(mesh: .generateBox(size: [0.05, 0.08, 0.4]), materials: [SimpleMaterial(color: .darkGray, isMetallic: true)])
        }
        bounds[name] = (model.boundsMin, model.boundsMax)
        var descriptors: [MeshDescriptor] = []
        var materials: [RealityKit.Material] = []
        for (i, p) in model.parts.enumerated() {
            var d = MeshDescriptor(name: "\(name)-\(i)")
            d.positions = MeshBuffers.Positions(p.positions)
            d.normals = MeshBuffers.Normals(p.normals)
            if p.uvs.count == p.positions.count {
                // glTF puts v = 0 at the top of the image; RealityKit puts it at the bottom.
                d.textureCoordinates = MeshBuffers.TextureCoordinates(p.uvs.map { SIMD2($0.x, 1 - $0.y) })
            }
            d.primitives = .triangles(p.indices)
            d.materials = .allFaces(UInt32(i))
            descriptors.append(d)
            var m = PhysicallyBasedMaterial()
            m.baseColor = .init(tint: UIColor(red: CGFloat(p.color.x), green: CGFloat(p.color.y), blue: CGFloat(p.color.z), alpha: 1))
            if let bytes = p.baseColorImage, p.uvs.count == p.positions.count,
               let cg = UIImage(data: bytes)?.cgImage,
               let tex = try? TextureResource(image: cg, options: .init(semantic: .color)) {
                m.baseColor = .init(tint: .white, texture: .init(tex))
            }
            m.metallic = .init(floatLiteral: p.metallic)
            m.roughness = .init(floatLiteral: max(0.15, p.roughness))
            m.faceCulling = .none
            materials.append(m)
        }
        guard let mesh = try? MeshResource.generate(from: descriptors) else {
            return ModelEntity(mesh: .generateBox(size: 0.1), materials: [SimpleMaterial()])
        }
        return ModelEntity(mesh: mesh, materials: materials)
    }

    /// Whether a model file ships with the app.
    func has(_ name: String) -> Bool {
        Bundle.main.url(forResource: name, withExtension: "glb", subdirectory: "Models") != nil
            || Bundle.main.url(forResource: name, withExtension: "glb") != nil
    }

    /// Size across x of a model, in its own metres.
    func span(_ name: String) -> Float {
        _ = cache[name] ?? { let e = load(name); cache[name] = e; return e }()
        guard let b = bounds[name] else { return 1 }
        return max(0.01, b.1.x - b.0.x)
    }
}

enum Mat {
    static func glow(_ c: UIColor) -> UnlitMaterial {
        var m = UnlitMaterial(color: c)
        m.blending = .transparent(opacity: .init(floatLiteral: 0.95))
        return m
    }
    static func uiColor(_ rgb: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
}
