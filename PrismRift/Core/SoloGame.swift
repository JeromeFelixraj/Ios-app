import Foundation

public typealias V3 = SIMD3<Float>

@inline(__always) public func dot3(_ a: V3, _ b: V3) -> Float { (a * b).sum() }
@inline(__always) public func len3(_ a: V3) -> Float { dot3(a, a).squareRoot() }
@inline(__always) public func norm3(_ a: V3) -> V3 { let l = len3(a); return l > 1e-6 ? a / l : V3(0, 0, -1) }
@inline(__always) public func cross3(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

/// Seedable random source so tests are repeatable.
public struct Rng {
    private var s: UInt64
    public init(seed: UInt64) { s = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    public mutating func next() -> Float {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Float(s >> 40) / Float(1 << 24)
    }
    public mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * next() }
    public mutating func sign() -> Float { next() < 0.5 ? -1 : 1 }
}

/// Solo mode. Drones are real objects in the room (ARKit world space, metres, y up): they stay where they
/// are when you turn, fly around you, dodge sideways at random and when you aim at them, fire bolts at
/// wherever you are standing, and scouts sometimes dive straight at you. Find them and shoot them down.
public final class SoloGame {
    public enum Kind: Int { case scout = 0, gunner = 1, heavy = 2 }

    public final class Drone {
        public let id: Int
        public let kind: Kind
        public var pos: V3
        public var vel = V3(0, 0, 0)
        public var hp: Int
        public let maxHp: Int
        public var attackIn: Float
        public var telegraph: Float = 0
        public var dodgeIn: Float
        public var wanderIn: Float = 0
        public var orbitAngle: Float
        public var orbitDir: Float
        public var heightOffset: Float = 0.6
        public var diving: Float = 0           // >0 while a scout is ramming the player
        public var hitFlash: Float = 0
        /// Visual size: the model is scaled so the drone is this many metres across.
        public var span: Float { kind == .scout ? 0.75 : (kind == .gunner ? 1.1 : 2.0) }
        public var radius: Float { span * 0.42 }
        public var model: String { kind == .scout ? "drone-wasp" : (kind == .gunner ? "drone-viper" : "drone-hornet") }

        init(id: Int, kind: Kind, pos: V3, orbitAngle: Float, orbitDir: Float, rng: inout Rng) {
            self.id = id; self.kind = kind; self.pos = pos; self.orbitAngle = orbitAngle; self.orbitDir = orbitDir
            maxHp = kind == .scout ? 30 : (kind == .gunner ? 70 : 280)
            hp = maxHp
            attackIn = rng.range(2.5, 5)
            dodgeIn = rng.range(0.6, 1.8)
        }
    }

    public struct Bolt { public let id: Int; public var pos: V3; public var vel: V3; public let dmg: Int }
    public struct Boom { public let pos: V3; public var t: Float; public let big: Bool }

    public private(set) var drones: [Drone] = []
    public private(set) var bolts: [Bolt] = []
    public private(set) var booms: [Boom] = []
    public private(set) var wave = 0
    public private(set) var score = 0
    public private(set) var nextWaveIn: Float = 3
    private var time: Float = 0
    private var rng: Rng
    private var nextId = 1

    public init(seed: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) { rng = Rng(seed: seed) }

    public func reset() { drones = []; bolts = []; booms = []; wave = 0; score = 0; nextWaveIn = 3 }

    public struct Events { public var damage = 0; public var fired = 0; public var rams = 0; public var dodges = 0 }

    /// Advances the world. `player` is the camera position, `forward` its view direction.
    public func update(dt: Float, player: V3, forward: V3) -> Events {
        var ev = Events()
        time += dt
        if drones.isEmpty {
            nextWaveIn -= dt
            if nextWaveIn <= 0 { spawnWave(around: player, forward: forward) }
        }
        let speedUp = 1 + min(0.6, Float(wave) * 0.05)
        var rammed: [Int] = []
        for d in drones {
            d.hitFlash = max(0, d.hitFlash - dt * 4)
            let toPlayer = player - d.pos
            let dist = len3(toPlayer)
            let dirToPlayer = norm3(toPlayer)

            // Wander: pick a fresh spot on the orbit every couple of seconds.
            d.wanderIn -= dt
            if d.wanderIn <= 0 {
                d.wanderIn = rng.range(1.2, 2.8)
                d.orbitAngle += rng.range(-1.2, 1.2)
                if rng.next() < 0.3 { d.orbitDir = -d.orbitDir }
                d.heightOffset = rng.range(-0.4, d.kind == .heavy ? 2.2 : 1.6)
            }
            d.orbitAngle += d.orbitDir * (d.kind == .scout ? 0.45 : 0.25) * dt * speedUp
            let radius: Float = d.kind == .scout ? 3.2 : (d.kind == .gunner ? 4.2 : 6.0)
            var goal = player + V3(sin(d.orbitAngle) * radius, d.heightOffset, cos(d.orbitAngle) * radius)
            if d.diving > 0 {
                d.diving -= dt
                goal = player
                if dist < 0.7 {           // the scout reached you: it hits and blows up
                    ev.damage += 14; ev.rams += 1; rammed.append(d.id)
                    booms.append(Boom(pos: d.pos, t: 0, big: true))
                    continue
                }
            }

            // Steering toward the goal, plus a dodge impulse now and then.
            let maxSpeed: Float = (d.diving > 0 ? 5.5 : (d.kind == .scout ? 3.2 : (d.kind == .gunner ? 2.4 : 1.4))) * speedUp
            let accel = (goal - d.pos) * (d.diving > 0 ? 6 : 1.8) - d.vel * 1.6
            d.vel += accel * dt
            d.dodgeIn -= dt
            let aimedAt = dot3(forward, -dirToPlayer) > 0.985 && dist < 25
            if d.dodgeIn <= 0 || (aimedAt && d.dodgeIn < 0.9 && d.kind != .heavy) {
                let side = norm3(cross3(dirToPlayer, V3(0, 1, 0)))
                let burst: Float = d.kind == .scout ? 4.5 : (d.kind == .gunner ? 3.4 : 1.8)
                d.vel += side * rng.sign() * burst + V3(0, rng.range(-1.2, 1.2), 0)
                d.dodgeIn = aimedAt ? rng.range(0.5, 1.1) : rng.range(0.9, 2.4)
                ev.dodges += 1
            }
            let sp = len3(d.vel)
            let cap = maxSpeed * 1.8   // dodges can briefly exceed cruise speed
            if sp > cap { d.vel = d.vel / sp * cap }
            d.pos += d.vel * dt
            // keep off the floor and out of the player's face
            d.pos.y = max(player.y - 1.2, d.pos.y)
            if d.diving <= 0 && dist < 1.6 { d.pos -= dirToPlayer * (1.6 - dist) }

            // Attacks: blink as a warning, then fire. Scouts sometimes dive at you instead.
            if d.telegraph > 0 {
                d.telegraph -= dt
                if d.telegraph <= 0 {
                    if d.kind == .scout && rng.next() < 0.35 {
                        d.diving = 3
                    } else {
                        let shots = d.kind == .heavy ? 3 : 1
                        let sp: Float = 4.2 + Float(wave) * 0.15
                        let side = norm3(cross3(dirToPlayer, V3(0, 1, 0)))
                        for i in 0..<shots {
                            let off = side * (Float(i) - Float(shots - 1) / 2) * 0.5
                            let dir = norm3(player + off - d.pos)
                            bolts.append(Bolt(id: nextId, pos: d.pos + dir * d.radius, vel: dir * sp, dmg: d.kind == .scout ? 8 : 12))
                            nextId += 1
                        }
                        ev.fired += 1
                    }
                    let base: Float = d.kind == .scout ? 4.2 : (d.kind == .gunner ? 3.2 : 3.6)
                    d.attackIn = base * rng.range(0.8, 1.3) * (1 - min(0.4, Float(wave) * 0.03))
                }
            } else if d.diving <= 0 {
                d.attackIn -= dt
                if d.attackIn <= 0 { d.telegraph = 0.9 }
            }
        }
        if !rammed.isEmpty { drones.removeAll { rammed.contains($0.id) } }

        var keep: [Bolt] = []
        for var b in bolts {
            b.pos += b.vel * dt
            let r = len3(b.pos - player)
            if r < 0.45 { ev.damage += b.dmg } else if r < 40 { keep.append(b) }
        }
        bolts = keep
        for i in booms.indices { booms[i].t += dt * 1.8 }
        booms.removeAll { $0.t >= 1 }
        return ev
    }

    private func spawnWave(around player: V3, forward: V3) {
        wave += 1
        let count = 1 + wave
        let facing = atan2(forward.x, forward.z)
        for i in 0..<count {
            let kind: Kind = (i == 0 && wave % 5 == 0) ? .heavy : (rng.next() < 0.25 + Float(wave) * 0.05 ? .gunner : .scout)
            // half of each wave arrives from outside your view, so you have to look for them
            let a = i % 2 == 0 ? facing + rng.range(-0.7, 0.7) : facing + .pi + rng.range(-1.4, 1.4)
            let dist = rng.range(7, 10)
            let pos = player + V3(sin(a) * dist, rng.range(0, 2), cos(a) * dist)
            drones.append(Drone(id: nextId, kind: kind, pos: pos, orbitAngle: a, orbitDir: rng.sign(), rng: &rng))
            nextId += 1
        }
        nextWaveIn = 4
    }

    public struct ShotResult { public let distance: Float; public let points: Int; public let killed: Bool; public let hitDrone: Bool; public let point: V3 }

    /// Casts one bullet from `origin` along `dir`. Returns what it hit first, or nil for a miss.
    public func shoot(origin: V3, dir rawDir: V3, damage: Int) -> ShotResult? {
        let dir = norm3(rawDir)
        func hit(_ c: V3, _ r: Float) -> Float? {
            let oc = c - origin
            let t = dot3(oc, dir)
            if t < 0.2 { return nil }
            let d2 = dot3(oc, oc) - t * t
            return d2 <= r * r ? t : nil
        }
        var best = Float.greatestFiniteMagnitude
        var drone: Drone? = nil
        var bolt: Int? = nil
        for d in drones { if let t = hit(d.pos, d.radius), t < best { best = t; drone = d; bolt = nil } }
        for (i, b) in bolts.enumerated() { if let t = hit(b.pos, 0.25), t < best { best = t; bolt = i; drone = nil } }
        if let bi = bolt {
            let b = bolts.remove(at: bi)
            booms.append(Boom(pos: b.pos, t: 0.5, big: false))
            score += 10
            return ShotResult(distance: best, points: 10, killed: false, hitDrone: false, point: b.pos)
        }
        guard let d = drone else { return nil }
        d.hp -= damage
        d.hitFlash = 1
        let point = origin + dir * best
        if d.hp <= 0 {
            drones.removeAll { $0 === d }
            booms.append(Boom(pos: d.pos, t: 0, big: true))
            let pts = d.kind == .scout ? 100 : (d.kind == .gunner ? 200 : 1000)
            score += pts
            return ShotResult(distance: best, points: pts, killed: true, hitDrone: true, point: point)
        }
        return ShotResult(distance: best, points: 0, killed: false, hitDrone: true, point: point)
    }
}

/// Ammo and health crystals that float at fixed spots in the room. Walk into one, or hold your aim on it.
public final class PickupField {
    public enum Kind { case ammo, med }
    public struct Item { public let id: Int; public let kind: Kind; public let pos: V3; public var aimed: Float }
    public private(set) var items: [Item] = []
    private var nextSpawn: Float = 6
    private var rng = Rng(seed: 77)
    private var nextId = 1
    public init() {}

    public func reset() { items = []; nextSpawn = 6 }

    /// Returns the pickups collected this step.
    public func update(dt: Float, player: V3, forward: V3) -> [Kind] {
        nextSpawn -= dt
        if nextSpawn <= 0 && items.count < 3 {
            nextSpawn = rng.range(10, 16)
            let a = rng.range(0, 2 * .pi), d = rng.range(1.6, 3.2)
            items.append(Item(id: nextId, kind: rng.next() < 0.5 ? .ammo : .med,
                              pos: player + V3(sin(a) * d, rng.range(-0.5, 0.3), cos(a) * d), aimed: 0))
            nextId += 1
        }
        var got: [Kind] = []
        var keep: [Item] = []
        for var it in items {
            let to = it.pos - player
            let aiming = dot3(norm3(to), forward) > 0.992
            it.aimed = aiming ? it.aimed + dt : max(0, it.aimed - dt * 2)
            if len3(to) < 0.8 || it.aimed >= 0.6 { got.append(it.kind) } else { keep.append(it) }
        }
        items = keep
        return got
    }
}
