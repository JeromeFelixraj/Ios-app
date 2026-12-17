import RealityKit
import UIKit

private func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
private func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
private func deg(_ d: Float) -> Float { d * .pi / 180 }

/// The gun held in front of the camera. It is attached to the camera, so it moves with the phone, and it
/// points straight ahead (no cant), so bullets leave the barrel along the line to the crosshair.
@MainActor
final class GunRig {
    /// Attached to the camera. Its z scale makes the gun look like a 60 degree FOV viewmodel on a narrow phone camera.
    let root = Entity()
    /// The gun's own pose (hip, aim, recoil, lean) inside `root`.
    private let pose = Entity()
    private var model = ModelEntity()
    private var hands: ModelEntity?
    private let flash: ModelEntity
    private let flashLight = PointLight()
    private(set) var weapon: Weapon
    var aiming = false
    var hidden = false { didSet { root.isEnabled = !hidden } }
    private var adsT: Float = 0
    private var drawT: Float = 0
    private var recoilZ: Float = 0, recoilP: Float = 0, recoilYaw: Float = 0
    private var swayX: Float = 0, swayY: Float = 0
    private var leanS: Float = 0
    private var time: Float = 0
    private var flashT: Float = 0
    private var reloadStart: CFTimeInterval = 0
    private var reloadDur: Float = 0
    var reloading: Bool { reloadDur > 0 }

    init(weapon: Weapon) {
        self.weapon = weapon
        flash = ModelEntity(mesh: .generateSphere(radius: 0.03), materials: [Mat.glow(UIColor(red: 1, green: 0.8, blue: 0.4, alpha: 1))])
        flashLight.light.color = UIColor(red: 1, green: 0.75, blue: 0.4, alpha: 1)
        flashLight.light.attenuationRadius = 3
        flashLight.light.intensity = 0
        root.addChild(pose)
        setWeapon(weapon)
    }

    func setWeapon(_ w: Weapon) {
        weapon = w
        model.removeFromParent()
        model = ModelLibrary.shared.entity(w.model)
        pose.addChild(model)
        // gloved hands are modelled in the gun's own space, so they ride along with every gun motion
        if ModelLibrary.shared.has(w.handsModel) {
            let h = ModelLibrary.shared.entity(w.handsModel)
            model.addChild(h)
            hands = h
        } else {
            hands = nil
        }
        flash.removeFromParent(); flashLight.removeFromParent()
        flash.position = w.muzzle + V3(0, 0, -0.02)
        flashLight.position = w.muzzle
        flash.isEnabled = false
        model.addChild(flash); model.addChild(flashLight)
        drawT = 0
        reloadDur = 0
    }

    /// Camera vertical field of view in radians; sets how much the gun is stretched in depth so it is drawn
    /// as if seen through a 60 degree lens.
    func setCameraFov(_ fov: Float) {
        guard fov > 0.1, fov < 3 else { return }
        let k = tan(Float.pi / 6) / tan(fov / 2)
        viewStretch = max(1, min(2.6, k))
    }
    private var viewStretch: Float = 1

    func beginReload(seconds: Float) { reloadStart = CACurrentMediaTime(); reloadDur = seconds }
    func endReload() { reloadDur = 0 }

    func fire() {
        let ads = adsT > 0.5
        recoilZ += weapon.recoilBack * (ads ? 0.6 : 1)
        recoilP += weapon.recoilPitch * (ads ? 0.55 : 1)
        recoilYaw += Float.random(in: -0.5...0.5) * weapon.recoilPitch * 0.3
        flashT = 0.055
    }

    /// Muzzle tip in world space, for the start of the tracer.
    func muzzleWorld() -> V3 { model.convert(position: weapon.muzzle, to: nil) }

    /// `tilt` is how far the phone is rolled, in radians: positive when tilted to the right (clockwise).
    func update(dt: Float, yawRate: Float, pitchRate: Float, tilt: Float, shake: (Float, Float, Float)) {
        time += dt
        adsT += ((aiming && !reloading ? 1 : 0) - adsT) * (1 - exp(-dt * 11))
        drawT = min(1, drawT + dt / 0.35)
        recoilZ *= exp(-dt * 13); recoilP *= exp(-dt * 9); recoilYaw *= exp(-dt * 9)
        let k: Float = adsT > 0.5 ? 0.35 : 1
        // the gun trails behind your turns, like it has weight
        swayX += (max(-0.03, min(0.03, -yawRate * 0.010 * k)) - swayX) * (1 - exp(-dt * 6))
        swayY += (max(-0.03, min(0.03, -pitchRate * 0.010 * k)) - swayY) * (1 - exp(-dt * 6))
        // tilt the phone right and you lean and peek right: the gun slides and rolls toward that side
        let leanTarget: Float = max(-0.6, min(0.6, tilt)) * (1 - adsT * 0.7)
        leanS += (leanTarget - leanS) * (1 - exp(-dt * 8))
        let rp = reloadPose()
        let e = adsT * adsT * (3 - 2 * adsT)
        let bob = sin(time * 1.7) * 0.0016 * (1 - e * 0.8)
        let draw = 1 - drawT
        let w = weapon
        let leanX: Float = leanS * 0.045
        let x = lerp(w.hip.x, w.ads.x, e) + swayX + leanX + rp.0 + shake.0 * 0.006
        let y = lerp(w.hip.y, w.ads.y, e) + swayY + bob - draw * draw * 0.28 + rp.1 + shake.1 * 0.006
        let z = lerp(w.hip.z, w.ads.z, e) + recoilZ + rp.2
        pose.position = V3(x, y, z)
        // aiming down the sights goes back to the true camera lens, so the sights line up with the picture
        root.scale = V3(1, 1, 1 + (viewStretch - 1) * (1 - e))
        let leanDeg: Float = -leanS * 30
        let roll = simd_quatf(angle: deg(rp.3 + leanDeg + shake.2 * 2.5), axis: [0, 0, 1])
        let pitch = simd_quatf(angle: deg(recoilP + rp.4 + draw * 30 + w.hipPitch * (1 - e)), axis: [1, 0, 0])
        let yaw = simd_quatf(angle: deg(recoilYaw - swayX * 20), axis: [0, 1, 0])
        pose.orientation = roll * pitch * yaw

        flashT -= dt
        flash.isEnabled = flashT > 0
        if flashT > 0 {
            flash.scale = V3(repeating: Float.random(in: 0.8...1.4))
            flash.orientation = simd_quatf(angle: Float.random(in: 0...(2 * .pi)), axis: [0, 0, 1])
        }
        flashLight.light.intensity = flashT > 0 ? 40_000 : 0
    }

    /// Reload choreography: the gun cants up and in so the magazine well faces you, and each beat
    /// (magazine out, in, rack, shell) adds a short damped jolt so the motion has weight. Returns x, y, z, roll, pitch.
    private func reloadPose() -> (Float, Float, Float, Float, Float) {
        guard reloadDur > 0 else { return (0, 0, 0, 0, 0) }
        let t = Float(CACurrentMediaTime() - reloadStart)
        let p = max(0, min(1, t / reloadDur))
        let shotgun = weapon.sound == .shotgun, pistol = weapon.sound == .pistol
        let outA: Float = shotgun ? 0.74 : (weapon.sound == .sniper ? 0.58 : 0.64)
        let c = smooth(0, 0.13, p) * (1 - smooth(outA, outA + 0.14, p))
        let liftY: Float = pistol ? 0.035 : 0.022
        let rollDeg: Float = shotgun ? -52 : (pistol ? -34 : -27)
        let pitchDeg: Float = pistol ? 26 : 17
        var r: (Float, Float, Float, Float, Float) = (-0.035 * c, liftY * c, 0.02 * c, rollDeg * c, pitchDeg * c)
        for cue in weapon.reloadCues {
            let d = t - Float(cue.at) * reloadDur
            if d < 0 { continue }
            let j = exp(-9 * d) * cos(26 * d)
            switch cue.kind {
            case .magOut: r.1 -= 0.012 * j; r.3 += 5 * j
            case .magIn: r.1 += 0.017 * j; r.4 += 3.5 * j; r.3 -= 3 * j
            case .rack: r.2 += 0.028 * j; r.3 -= 6 * j; r.4 += 2 * j
            case .shell: r.2 -= 0.009 * j; r.1 += 0.004 * j
            }
        }
        return r
    }
}

/// Everything that lives in the room: drones, their bolts, explosions, tracers and pickups.
@MainActor
final class WorldFX {
    let root = AnchorEntity(world: .zero)

    private final class DroneNode {
        let node = Entity()
        let body: ModelEntity
        let warn: ModelEntity
        let barFill: ModelEntity
        let bar = Entity()
        var pop: Float = 0
        let baseScale: Float
        init(body: ModelEntity, baseScale: Float, span: Float) {
            self.body = body; self.baseScale = baseScale
            warn = ModelEntity(mesh: .generateSphere(radius: span * 0.12), materials: [Mat.glow(.systemRed)])
            barFill = ModelEntity(mesh: .generateBox(size: [1, 1, 1]), materials: [Mat.glow(UIColor(red: 1, green: 0.25, blue: 0.3, alpha: 1))])
            let bg = ModelEntity(mesh: .generateBox(size: [1, 1, 1]), materials: [Mat.glow(UIColor(white: 0, alpha: 0.6))])
            bg.scale = [span * 0.6, 0.035, 0.01]
            barFill.scale = [span * 0.6, 0.03, 0.012]
            bar.addChild(bg); bar.addChild(barFill)
            bar.position = [0, span * 0.45, 0]
            body.scale = V3(repeating: baseScale)
            node.addChild(body); node.addChild(warn); node.addChild(bar)
        }
    }

    private struct Tracer { let e: ModelEntity; let from: V3; let to: V3; var head: Float; let length: Float }
    private struct Boom { let e: ModelEntity; let big: Bool }

    private var drones: [Int: DroneNode] = [:]
    private var bolts: [Int: Entity] = [:]
    private var booms: [Boom] = []
    private var tracers: [Tracer] = []
    private var pickups: [Int: ModelEntity] = [:]
    private var t: Float = 0
    private let boltMesh = MeshResource.generateSphere(radius: 0.08)
    private let glowMesh = MeshResource.generateSphere(radius: 0.17)
    private let tracerMesh = MeshResource.generateBox(size: [0.012, 0.012, 1])
    private let boomMesh = MeshResource.generateSphere(radius: 0.5)

    // MARK: drones

    func sync(game: SoloGame, camera: V3, dt: Float) {
        t += dt
        var seen = Set<Int>()
        for d in game.drones {
            seen.insert(d.id)
            let n = drones[d.id] ?? {
                let body = ModelLibrary.shared.entity(d.model)
                let s = d.span / ModelLibrary.shared.span(d.model)
                let node = DroneNode(body: body, baseScale: s, span: d.span)
                root.addChild(node.node)
                drones[d.id] = node
                return node
            }()
            n.node.position = d.pos + V3(0, sin(t * 3 + Float(d.id)) * 0.05, 0)
            // face the player, banked by sideways speed
            let to = camera - d.pos
            let yaw = atan2(-to.x, -to.z)
            let right = V3(cos(yaw), 0, -sin(yaw))
            let bank = max(-0.6, min(0.6, -dot3(d.vel, right) * 0.12))
            n.node.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0]) * simd_quatf(angle: bank, axis: [0, 0, 1])
            if d.hitFlash >= 0.99 { n.pop = 1 }
            n.pop = max(0, n.pop - dt * 6)
            let wide: Float = n.baseScale * (1 + 0.18 * n.pop)
            let tall: Float = n.baseScale * (1 - 0.12 * n.pop)
            n.body.scale = V3(wide, tall, wide)
            n.warn.isEnabled = d.telegraph > 0 ? Int(d.telegraph * 10) % 2 == 0 : d.diving > 0
            n.barFill.scale.x = max(0.001, d.span * 0.6 * Float(d.hp) / Float(d.maxHp))
            n.barFill.position.x = -d.span * 0.3 * (1 - Float(d.hp) / Float(d.maxHp))
            n.bar.isEnabled = d.hp < d.maxHp
        }
        for (id, n) in drones where !seen.contains(id) { n.node.removeFromParent(); drones[id] = nil }

        var seenB = Set<Int>()
        for b in game.bolts {
            seenB.insert(b.id)
            let e = bolts[b.id] ?? {
                let e = ModelEntity(mesh: boltMesh, materials: [Mat.glow(UIColor(red: 1, green: 0.2, blue: 0.25, alpha: 1))])
                let g = ModelEntity(mesh: glowMesh, materials: [Mat.glow(UIColor(red: 1, green: 0.1, blue: 0.2, alpha: 0.3))])
                g.components.set(OpacityComponent(opacity: 0.35))
                e.addChild(g)
                root.addChild(e)
                bolts[b.id] = e
                return e
            }()
            e.position = b.pos
        }
        for (id, e) in bolts where !seenB.contains(id) { e.removeFromParent(); bolts[id] = nil }

        // explosions come from the game's list; spawn new ones
        while booms.count < game.booms.count {
            let src = game.booms[booms.count]
            let e = ModelEntity(mesh: boomMesh, materials: [Mat.glow(UIColor(red: 1, green: 0.6, blue: 0.2, alpha: 1))])
            e.position = src.pos
            root.addChild(e)
            booms.append(Boom(e: e, big: src.big))
        }
        while booms.count > game.booms.count { booms.removeFirst().e.removeFromParent() }
        for (i, b) in booms.enumerated() {
            let tt = game.booms[i].t
            b.e.scale = V3(repeating: (b.big ? 2.4 : 0.7) * (0.2 + tt))
            b.e.components.set(OpacityComponent(opacity: max(0, 1 - tt)))
        }
    }

    func clearDrones() {
        drones.values.forEach { $0.node.removeFromParent() }; drones = [:]
        bolts.values.forEach { $0.removeFromParent() }; bolts = [:]
        booms.forEach { $0.e.removeFromParent() }; booms = []
    }

    // MARK: tracers and impacts

    func tracer(from: V3, to: V3, hit: Bool) {
        let e = ModelEntity(mesh: tracerMesh, materials: [Mat.glow(hit ? UIColor(red: 1, green: 0.9, blue: 0.5, alpha: 1)
                                                                       : UIColor(red: 1, green: 0.95, blue: 0.8, alpha: 0.9))])
        root.addChild(e)
        tracers.append(Tracer(e: e, from: from, to: to, head: 0, length: min(1.6, len3(to - from) * 0.4)))
    }

    func spark(at p: V3) {
        let e = ModelEntity(mesh: boomMesh, materials: [Mat.glow(UIColor(red: 1, green: 0.85, blue: 0.4, alpha: 1))])
        e.position = p
        e.scale = V3(repeating: 0.12)
        root.addChild(e)
        let start = CACurrentMediaTime()
        sparks.append((e, start))
    }
    private var sparks: [(ModelEntity, CFTimeInterval)] = []

    func update(dt: Float) {
        var keep: [Tracer] = []
        for var tr in tracers {
            tr.head += dt * 60   // metres per second: fast, but slow enough to see the bullet travel
            let total = len3(tr.to - tr.from)
            if tr.head - tr.length > total { tr.e.removeFromParent(); continue }
            let dir = norm3(tr.to - tr.from)
            let headD = min(tr.head, total), tailD = max(0, tr.head - tr.length)
            let a = tr.from + dir * tailD, b = tr.from + dir * headD
            let segLen = max(0.01, headD - tailD)
            tr.e.position = (a + b) / 2
            tr.e.look(at: b, from: (a + b) / 2, relativeTo: nil)
            tr.e.scale = [1, 1, segLen]
            keep.append(tr)
        }
        tracers = keep
        let now = CACurrentMediaTime()
        sparks.removeAll { (e, st) in
            let k = Float(now - st) / 0.25
            if k >= 1 { e.removeFromParent(); return true }
            e.scale = V3(repeating: 0.08 + 0.25 * k)
            e.components.set(OpacityComponent(opacity: 1 - k))
            return false
        }
        for (_, p) in pickups { p.orientation = simd_quatf(angle: t * 1.5, axis: [0, 1, 0]) * simd_quatf(angle: .pi / 4, axis: [1, 0, 1]) }
    }

    // MARK: pickups

    func sync(pickups field: PickupField) {
        var seen = Set<Int>()
        for it in field.items {
            seen.insert(it.id)
            let e = pickups[it.id] ?? {
                let c: UIColor = it.kind == .ammo ? UIColor(red: 1, green: 0.8, blue: 0.2, alpha: 1) : UIColor(red: 0.45, green: 1, blue: 0.4, alpha: 1)
                var m = PhysicallyBasedMaterial()
                m.baseColor = .init(tint: c)
                m.emissiveColor = .init(color: c)
                m.emissiveIntensity = 1.2
                m.roughness = 0.2
                let e = ModelEntity(mesh: .generateBox(size: 0.16, cornerRadius: 0.02), materials: [m])
                root.addChild(e)
                pickups[it.id] = e
                return e
            }()
            e.position = it.pos + V3(0, sin(t * 2 + Float(it.id)) * 0.05, 0)
            e.scale = V3(repeating: 1 + it.aimed * 0.6)
        }
        for (id, e) in pickups where !seen.contains(id) { e.removeFromParent(); pickups[id] = nil }
    }
}
