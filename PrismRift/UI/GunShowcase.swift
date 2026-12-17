import Combine
import RealityKit
import SwiftUI

/// A slowly turning 3D gun on a transparent background, for the home and armory screens. Drag to spin it.
struct GunShowcase: UIViewRepresentable {
    let model: String

    final class Coordinator {
        var arView: ARView?
        let pivot = Entity()
        var current = ""
        var sub: Cancellable?
        var spin: Float = 0.6
        var angle: Float = -0.6
        var dragVel: Float = 0
        @objc func pan(_ g: UIPanGestureRecognizer) {
            let v = Float(g.velocity(in: g.view).x) / 300
            if g.state == .changed { dragVel = v }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let v = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        v.environment.background = .color(.clear)
        v.backgroundColor = .clear
        v.isOpaque = false
        v.renderOptions.insert(.disableMotionBlur)
        let anchor = AnchorEntity(world: .zero)
        anchor.addChild(context.coordinator.pivot)
        let cam = PerspectiveCamera()
        cam.camera.fieldOfViewInDegrees = 30
        cam.look(at: .zero, from: [0, 0.12, 1.9], relativeTo: nil)
        anchor.addChild(cam)
        let key = DirectionalLight()
        key.light.intensity = 3500
        key.look(at: .zero, from: [0.8, 1.2, 1.2], relativeTo: nil)
        let rim = DirectionalLight()
        rim.light.intensity = 2500
        rim.light.color = UIColor(red: 0.5, green: 0.7, blue: 1, alpha: 1)
        rim.look(at: .zero, from: [-1.2, 0.4, -1], relativeTo: nil)
        anchor.addChild(key); anchor.addChild(rim)
        v.scene.addAnchor(anchor)
        context.coordinator.arView = v
        let c = context.coordinator
        context.coordinator.sub = v.scene.subscribe(to: SceneEvents.Update.self) { e in
            let dt = Float(e.deltaTime)
            c.dragVel *= exp(-dt * 3)
            c.angle += (c.spin * 0.5 + c.dragVel) * dt
            c.pivot.orientation = simd_quatf(angle: 0.12, axis: [1, 0, 0]) * simd_quatf(angle: c.angle, axis: [0, 1, 0])
        }
        v.addGestureRecognizer(UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan)))
        setModel(model, context.coordinator)
        return v
    }

    func updateUIView(_ uiView: ARView, context: Context) { setModel(model, context.coordinator) }

    static func dismantleUIView(_ uiView: ARView, coordinator: Coordinator) { coordinator.sub?.cancel() }

    private func setModel(_ name: String, _ c: Coordinator) {
        guard name != c.current else { return }
        c.current = name
        c.pivot.children.removeAll()
        let e = ModelLibrary.shared.entity(name)
        guard let b = ModelLibrary.shared.bounds[name] else { c.pivot.addChild(e); return }
        // centre the gun and fit its length to the frame, with the gun side-on to the camera
        let size = b.1 - b.0
        let s = 1.15 / max(size.z, size.x, 0.05)
        let holder = Entity()
        e.position = -(b.0 + b.1) / 2
        holder.addChild(e)
        holder.scale = V3(repeating: s)
        holder.orientation = simd_quatf(angle: .pi / 2, axis: [0, 1, 0])
        c.pivot.addChild(holder)
        c.angle = -0.5
        // a small pop as the new gun appears
        holder.scale = V3(repeating: s * 0.8)
        holder.move(to: Transform(scale: V3(repeating: s), rotation: holder.orientation, translation: .zero), relativeTo: c.pivot, duration: 0.25, timingFunction: .easeOut)
    }
}
