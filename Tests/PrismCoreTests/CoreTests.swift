import XCTest
@testable import PrismCore

final class CoreTests: XCTestCase {
    func testRoomCodeRoundTripAndAndroidValues() {
        for ip in ["192.168.1.23", "10.0.0.5", "172.20.10.1", "192.168.43.1"] {
            let code = RoomCode.encode(ip)!
            XCTAssertEqual(code.count, 7)
            XCTAssertEqual(RoomCode.decode(code), ip)
            XCTAssertEqual(RoomCode.decode(code.lowercased()), ip)
        }
        // Same codes as the Android build makes for the same addresses
        XCTAssertEqual(RoomCode.encode("192.168.1.23"), "5NWX3RY")
        XCTAssertEqual(RoomCode.encode("172.20.10.1"), "59V4AJQ")
        XCTAssertEqual(RoomCode.decode("10.0.0.9"), "10.0.0.9")
        XCTAssertNil(RoomCode.decode("!!"))
        XCTAssertNil(RoomCode.decode(""))
    }

    func testWireFraming() {
        var buf = Wire.encode(["t": "hello", "name": "Ana"])
        buf.append(Wire.encode(["t": "start"]))
        buf.append(Data("{\"t\":\"sh".utf8))
        let lines = Wire.takeLines(&buf)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(Wire.decode(lines[0])?.str("name"), "Ana")
        XCTAssertEqual(String(data: buf, encoding: .utf8), "{\"t\":\"sh")
    }

    func testFreeForAllMatchFlow() {
        var t: Int64 = 1_000_000
        let room = RoomLogic(mode: "ffa", clock: { t })
        let a = room.hello(name: "Host"), b = room.hello(name: "Guest")
        XCTAssertEqual(a.id, 1); XCTAssertEqual(b.id, 2)
        guard case .to(1, let w) = a.out[0] else { return XCTFail() }
        XCTAssertEqual(w.str("t"), "welcome"); XCTAssertTrue(w.bool("host"))
        _ = room.message(["t": "start"], from: 2)
        XCTAssertEqual(room.phase, "lobby", "only the host can start")
        _ = room.message(["t": "start"], from: 1)
        XCTAssertEqual(room.phase, "match")
        XCTAssertNotNil(room.hello(name: "Late").reject)
        for _ in 0..<4 { _ = room.message(["t": "shot", "target": 2, "dmg": 25], from: 1) }
        XCTAssertFalse(room.players[1].alive)
        XCTAssertEqual(room.players[0].kills, 1)
        t += Rules.respawnMs + 10
        _ = room.tick()
        XCTAssertTrue(room.players[1].alive)
        XCTAssertEqual(room.players[1].hp, 100)
        t += Rules.matchMs
        _ = room.tick()
        XCTAssertEqual(room.phase, "over")
    }

    func testClashSquadDownReviveAndRounds() {
        var t: Int64 = 5_000
        let room = RoomLogic(mode: "teams", clock: { t })
        for n in ["A", "B", "C", "D"] { _ = room.hello(name: n) }
        XCTAssertEqual(room.players.map { $0.team }, [0, 1, 0, 1])
        _ = room.message(["t": "start"], from: 1)
        _ = room.message(["t": "shot", "target": 3, "dmg": 100], from: 1)
        XCTAssertTrue(room.players[0].alive, "no friendly fire")
        _ = room.message(["t": "shot", "target": 1, "dmg": 100], from: 2)
        XCTAssertTrue(room.players[0].downed)
        _ = room.message(["t": "revive", "target": 1], from: 3)
        XCTAssertTrue(room.players[0].alive); XCTAssertEqual(room.players[0].hp, 40)
        // wipe blue: round goes to red
        _ = room.message(["t": "shot", "target": 2, "dmg": 100], from: 1)
        _ = room.message(["t": "shot", "target": 4, "dmg": 100], from: 1)
        XCTAssertEqual(room.score, [1, 0])
        t += Rules.intermissionMs + 1
        _ = room.tick()
        XCTAssertEqual(room.round, 2)
        XCTAssertTrue(room.players.allSatisfy { $0.alive && $0.hp == 100 })
    }

    func testStateJSONMatchesAndroidFields() {
        let room = RoomLogic(mode: "ffa", clock: { 0 })
        _ = room.hello(name: "X")
        let s = room.state()
        for k in ["t", "phase", "mode", "timeLeft", "round", "s0", "s1", "lastWinner", "intermission", "players"] { XCTAssertNotNil(s[k], k) }
        let p = (s["players"] as! [JSON])[0]
        for k in ["id", "name", "hp", "alive", "kills", "deaths", "scanned", "team", "color", "downed", "bleedIn", "respawnIn"] { XCTAssertNotNil(p[k], k) }
        let back = PlayerInfo.from(Wire.decode(Wire.encode(p).dropLast())!, now: 0)
        XCTAssertEqual(back.name, "X")
    }

    func testProfileQuantiseMatchesAndroidLayout() {
        let v: [Float] = [0.5, -1.0, 0.25, 0]
        let s = Profile.quantise(v)
        let bytes = [UInt8](Data(base64Encoded: s)!)
        XCTAssertEqual(Array(bytes[0..<4]), [0x3F, 0x80, 0x00, 0x00]) // 1.0f big-endian
        XCTAssertEqual(Array(bytes[4...]).map { Int8(bitPattern: $0) }, [63, -127, 31, 0])
        let back = Profile.dequantise(s)!
        XCTAssertEqual(back[1], -1, accuracy: 0.01)
        let p = Profile(colors: [[Float](repeating: 0.025, count: 80)], appleEmbs: [v])
        let j = Wire.decode(Wire.encode(["prof": p.toJSON()]).dropLast())!.obj("prof")!
        XCTAssertEqual((j["e"] as! [Any]).count, 0, "iPhones send no Android embeddings")
        let q = Profile.from(j)
        XCTAssertEqual(q.colors[0].count, 80); XCTAssertEqual(q.appleEmbs.count, 1)
    }

    func testSignatureSeesShirtColour() {
        // 100x200 image: red shirt rows 40..100, blue jeans 100..160
        var px = [UInt8](repeating: 0, count: 100 * 200 * 4)
        for y in 0..<200 { for x in 0..<100 {
            let i = (y * 100 + x) * 4
            let c: (UInt8, UInt8, UInt8) = y < 100 ? (220, 30, 40) : (30, 60, 200)
            px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2; px[i + 3] = 255
        } }
        let img = RGBAImage(width: 100, height: 200, bytes: px)
        let j = BodyJoints(leftShoulder: [30, 40], rightShoulder: [70, 40], leftHip: [35, 100], rightHip: [65, 100], leftKnee: [35, 160], rightKnee: [65, 160])
        let sig = Signature.from(img, j)!
        XCTAssertEqual(sig.count, 80)
        XCTAssertEqual(sig[0..<40].reduce(0, +), 1, accuracy: 0.001)
        XCTAssertGreaterThan(Signature.similarity(sig, sig), 0.99)
        var other = sig; other.swapAt(0, 3)
        let prof = Profile(colors: [sig])
        XCTAssertGreaterThan(Matcher.score(liveColor: sig, liveEmb: nil, prof), 0.99)
        let tracker = IdentityTracker()
        tracker.update(bodyCenterX: 0.5, color: sig, emb: nil, at: 0, profiles: [2: prof], present: [1, 2], me: 1)
        XCTAssertEqual(tracker.targetId, 2)
    }

    func testTrainingSeparatesLookalikesAndKeepsOldProfiles() {
        var rng = SystemRandomNumberGenerator()
        func around(_ c: [Float], _ k: Float) -> [Float] { c.map { $0 + Float.random(in: -k...k, using: &rng) } }
        let a0 = (0..<64).map { _ in Float.random(in: -1...1) }, b0 = (0..<64).map { _ in Float.random(in: -1...1) }
        let a = Profile(colors: [], appleEmbs: (0..<12).map { _ in around(a0, 0.3) }, appleTorso: (0..<6).map { _ in around(a0, 0.3) }, shape: 1.1)
        let b = Profile(colors: [], appleEmbs: (0..<12).map { _ in around(b0, 0.3) }, shape: 1.6)
        let cal = Trainer.train([2: a, 3: b])
        XCTAssertGreaterThan(cal[2]!.base[0], 0.2)
        XCTAssertGreaterThanOrEqual(cal[2]!.span[0], 0.05)
        let live = Sample(emb: around(a0, 0.3), shape: 1.1)
        XCTAssertGreaterThan(Matcher.score(live, a, cal[2]!), Matcher.score(live, b, cal[3]!) + 0.3)
        // a profile round-trips its new fields, and one without them still loads
        let back = Profile.from(a.toJSON())
        XCTAssertEqual(back.appleTorso.count, 6); XCTAssertEqual(back.shape, 1.1, accuracy: 1e-4)
        let old = Profile.from(["c": [[Double]](), "e": [String]()])
        XCTAssertEqual(old.shape, 0); XCTAssertTrue(old.appleLegs.isEmpty)
    }

    func testLockHoldsAndLearns() {
        let sig = (0..<80).map { $0 < 40 ? ($0 == 3 ? Float(1) : 0) : ($0 == 50 ? 1 : 0) }
        let prof = Profile(colors: [sig, sig])
        let t = IdentityTracker()
        for f in 0..<6 { t.update(bodyCenterX: 0.5, sample: Sample(color: sig), at: Int64(f) * 2000, profiles: [2: prof], present: [1, 2], me: 1) }
        XCTAssertEqual(t.targetId, 2)
        XCTAssertGreaterThan(t.memory[2]?.count ?? 0, 0, "very sure sightings are remembered")
        // a weaker frame does not drop the lock straight away
        var dim = sig; dim[3] = 0.6; dim[4] = 0.4
        t.update(bodyCenterX: 0.5, sample: Sample(color: dim), at: 13_000, profiles: [2: prof], present: [1, 2], me: 1)
        XCTAssertEqual(t.targetId, 2)
    }

    func testAugmentVariantsKeepSize() {
        let img = RGBAImage(width: 40, height: 96, bytes: [UInt8](repeating: 180, count: 40 * 96 * 4))
        for v in 0..<Augment.variants {
            let o = Augment.variant(img, v)
            XCTAssertEqual(o.width, 40); XCTAssertEqual(o.height, 96)
        }
        XCTAssertLessThan(Augment.variant(img, 2).bytes[0], 180, "dim")
        XCTAssertEqual(Augment.variant(img, 4).bytes[(10 * 40 + 20) * 4], 24, "phone over the face")
        XCTAssertEqual(Augment.spaced(Array(0..<30), 12).count, 12)
        let g = Signature.lightGain(200, 150, 100)
        XCTAssertLessThan(g.x, g.z, "warm light is pulled towards grey")
    }

    func testDronesLiveInTheWorldDodgeAndAttack() {
        let g = SoloGame(seed: 42)
        let player = V3(0, 1.5, 0)
        var fwd = V3(0, 0, -1)
        var ev = SoloGame.Events(), total = SoloGame.Events()
        for i in 0..<(60 * 40) {
            // the player turns round and round; drones must not follow the view
            let a = Float(i) * 0.01
            fwd = V3(sin(a), 0, -cos(a))
            ev = g.update(dt: 1 / 60, player: player, forward: fwd)
            total.damage += ev.damage; total.fired += ev.fired; total.dodges += ev.dodges
        }
        XCTAssertGreaterThan(g.wave, 0)
        XCTAssertGreaterThan(total.fired, 0, "drones shoot at the player")
        XCTAssertGreaterThan(total.dodges, 5, "drones dodge")
        XCTAssertGreaterThan(total.damage, 0, "bolts reach the player")
        for d in g.drones {
            XCTAssertGreaterThan(len3(d.pos - player), 1.0)
            XCTAssertGreaterThanOrEqual(d.span, 0.75, "drones are big")
        }
        // shoot straight at a drone
        if let d = g.drones.first {
            let r = g.shoot(origin: player, dir: d.pos - player, damage: 500)
            XCTAssertNotNil(r); XCTAssertTrue(r!.hitDrone)
        }
        XCTAssertNil(g.shoot(origin: player, dir: V3(0, 1, 0), damage: 10).flatMap { $0.hitDrone ? $0 : nil } == nil ? nil : 1)
    }

    func testDronesStayPutWhenPlayerOnlyTurns() {
        let g = SoloGame(seed: 7)
        let player = V3(0, 1.5, 0)
        for _ in 0..<(60 * 4) { _ = g.update(dt: 1 / 60, player: player, forward: V3(0, 0, -1)) }
        guard let d = g.drones.first else { return XCTFail("wave spawned") }
        let before = d.pos
        _ = g.update(dt: 1 / 60, player: player, forward: V3(1, 0, 0)) // a sharp turn
        XCTAssertLessThan(len3(d.pos - before), 0.2, "a turn of the phone doesn't drag drones along")
    }

    func testTraumaSettles() {
        let t = Trauma()
        t.add(1); t.add(1)
        XCTAssertEqual(t.value, 1)
        for _ in 0..<40 { _ = t.sample(dt: 1 / 60) }
        XCTAssertEqual(t.value, 0, accuracy: 0.001)
        XCTAssertTrue(t.sample(dt: 0.016) == (0, 0, 0))
    }

    func testLoadsGameModels() throws {
        let url = Bundle.module.url(forResource: "Fixtures/rifle", withExtension: "glb")!
        let m = try GLBModel.parse(Data(contentsOf: url))
        XCTAssertGreaterThan(m.parts.count, 3)
        XCTAssertEqual(m.boundsMin.z, -0.778, accuracy: 0.01, "barrel points down -z")
        for p in m.parts { XCTAssertEqual(p.positions.count, p.normals.count); XCTAssertEqual(p.indices.count % 3, 0) }
        let d = try GLBModel.parse(Data(contentsOf: Bundle.module.url(forResource: "Fixtures/drone-hornet", withExtension: "glb")!))
        XCTAssertEqual(d.boundsMax.x - d.boundsMin.x, 0.9, accuracy: 0.05)
    }

    func testRejoinKeepsSeatWithToken() {
        var now: Int64 = 1_000
        let room = RoomLogic(mode: "ffa", clock: { now })
        let a = room.hello(name: "Ana"), b = room.hello(name: "Ben")
        guard case .to(_, let welcome) = b.out[0] else { return XCTFail("no welcome") }
        let token = welcome.str("token")
        XCTAssertEqual(token.count, 20)
        XCTAssertEqual(room.state().int("host"), a.id)
        // ping is answered with pong
        if case .to(let id, let pong) = room.message(["t": "ping"], from: b.id!)[0] { XCTAssertEqual(id, b.id); XCTAssertEqual(pong.str("t"), "pong") }
        _ = room.disconnect(b.id!)
        XCTAssertEqual(room.players.count, 2, "seat is held")
        XCTAssertFalse(room.players[1].online)
        XCTAssertFalse(room.rejoin(id: b.id!, token: "wrong").ok)
        let r = room.rejoin(id: b.id!, token: token)
        XCTAssertTrue(r.ok)
        guard case .to(_, let w2) = r.out[0] else { return XCTFail() }
        XCTAssertTrue(w2.bool("rejoined"))
        XCTAssertTrue(room.players[1].online)
        // a seat not reclaimed within 45 s is freed
        _ = room.disconnect(b.id!)
        now += RoomLogic.seatHoldMs + 1
        _ = room.tick()
        XCTAssertEqual(room.players.map { $0.id }, [a.id!])
        XCTAssertFalse(room.rejoin(id: b.id!, token: token).ok)
    }

    func testLoadsTexturedHands() throws {
        let url = Bundle.module.url(forResource: "Fixtures/hands_pistol", withExtension: "glb")!
        let m = try GLBModel.parse(Data(contentsOf: url))
        XCTAssertEqual(m.parts.count, 1)
        let p = m.parts[0]
        XCTAssertEqual(p.uvs.count, p.positions.count)
        XCTAssertEqual(p.baseColorImage?.prefix(2), Data([0xFF, 0xD8]), "embedded JPEG")
        XCTAssertLessThan(m.boundsMax.z, 0.2, "hand sits on the grip, not behind the camera")
    }

    func testSoundsSynthesise() {
        let s = SfxSynth.all()
        for k in SoundKind.allCases { XCTAssertNotNil(s[k.rawValue], k.rawValue) }
        for k in ["magout", "magin", "rack", "shell", "hit", "kill", "boom", "zap"] { XCTAssertFalse(s[k]!.isEmpty, k) }
        XCTAssertLessThanOrEqual(s["RIFLE"]!.map(abs).max()!, 0.951)
    }

    func testArsenalMatchesAndroidDamage() {
        XCTAssertEqual(Arsenal.all.map { $0.damage }, [25, 14, 22, 100, 12, 20])
        XCTAssertEqual(Arsenal.all.map { $0.model }, ["pistol", "smg", "rifle", "sniper", "shotgun", "lmg"])
    }
}
