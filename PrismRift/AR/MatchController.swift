import ARKit
import Combine
import RealityKit
import SwiftUI

/// Values the SwiftUI HUD shows. Published only when something actually changed.
struct HUDState: Equatable {
    var hp = 100
    var color: UInt32 = 0xFFFFFF
    var mag = 0, magSize = 0, reserve = 0
    var reloading = false
    var weaponName = ""
    var weaponType = ""
    var info = ""
    var feed = ""
    var banner = ""
    var dead = ""
    var aiming = false
    var zoomLabel = ""
    var reviveLabel = "REVIVE"
    var scanText = ""
    var scanProgress: Float = 0
    var trackingNote = ""
    /// 0..1 while the match-start AI training runs, nil otherwise.
    var training: Float? = nil
    var paused = false
}

/// Per-frame overlay data drawn by a Canvas (crosshair, markers, arrows, boxes). Not observed, read every frame.
final class OverlayState {
    struct Arrow { var angle: CGFloat; var color: Color; var danger: Bool }
    struct Marker { var point: CGPoint; var label: String; var color: Color; var progress: CGFloat }
    var spread: CGFloat = 0
    var hitMarker: CGFloat = 0
    var hitKill = false
    var damageFlash: CGFloat = 0
    var lowHp = false
    var reduceFlash = false
    var scope: CGFloat = 0          // 0..1: how far the full-screen scope has come up
    var ironSights: CGFloat = 0     // 0..1: pistol / shotgun sights raised
    var zoomLabel = ""
    var sniperReticle = false
    var scopeKick: CGFloat = 0      // recoil kick inside the scope, in points
    var scopeSway = CGPoint.zero
    var arrows: [Arrow] = []
    var markers: [Marker] = []
    var bodyBox: CGRect? = nil
    var bodyOk = false
    var targetName: String? = nil
    var targetColor: Color = .white
    var targetHp: Int = -1
    var scanMode = false
    var guide: String = ""
}

@MainActor
final class MatchController: NSObject, ObservableObject, ARSessionDelegate {
    enum Kind { case scan, solo, multiplayer }

    let kind: Kind
    weak var app: AppModel?
    let arView: ARView
    @Published var hud = HUDState()
    let overlay = OverlayState()

    private let vision = VisionTracker()
    private let cameraAnchor = AnchorEntity(.camera)
    private var gun: GunRig?
    private var fovSet = false
    private let world = WorldFX()
    private let solo = SoloGame()
    private let pickups = PickupField()
    private let identity = IdentityTracker()
    private var updateSub: Cancellable?
    private var lastDetection: Detection?
    private var displayTransform = CGAffineTransform.identity
    private var camPos = V3(0, 0, 0), camFwd = V3(0, 0, -1), camRight = V3(1, 0, 0), camUp = V3(0, 1, 0)
    private var prevFwd = V3(0, 0, -1)
    private var running = true

    // weapon state
    private var mags = Arsenal.all.map { $0.magSize }
    private var reserves = Arsenal.all.map { $0.reserveStart }
    private var reloadingUntil: CFTimeInterval = 0
    private var reloadToken = 0
    private var nextShotAt: CFTimeInterval = 0
    private var fireHeld = false
    private var triggerUsed = false
    private var aiming = false
    private var bloom: Float = 0
    private var lastHudAt: CFTimeInterval = 0
    private var feedClearAt: CFTimeInterval = 0
    private var bannerClearAt: CFTimeInterval = 0
    private var reviveHeldSince: CFTimeInterval = 0
    private var lastRoundSeen = 0
    private var soloOverAt: CFTimeInterval = 0
    private var trackingNote = ""

    // scan state
    private let scanPhases: [Int64] = [4000, 10000, 4000, 10000]
    private var scanActive: Int64 = 0
    private var scanLastFrame: Int64 = 0
    private var scanLastSample: Int64 = 0
    private var scanColors: [[Float]] = []
    private var scanEmbs: [[Float]] = []
    private var scanTorso: [[Float]] = []
    private var scanLegs: [[Float]] = []
    private var scanShapes: [Float] = []
    private var scanThumbs: [RGBAImage] = []
    private var scanSampleCount = 0
    // match-start training
    private var trainingUntil: CFTimeInterval = 0
    private var trainingRunning = false
    private(set) var paused = false
    private var scanDone = false

    private var weapon: Weapon { Arsenal.all[app?.weaponIdx ?? 2] }

    init(app: AppModel, kind: Kind) {
        self.app = app
        self.kind = kind
        arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        super.init()
        arView.renderOptions.insert(.disableMotionBlur)
        arView.renderOptions.insert(.disableDepthOfField)
        arView.session.delegate = self
        let cfg = ARWorldTrackingConfiguration()
        cfg.worldAlignment = .gravity
        cfg.environmentTexturing = .automatic   // real reflections of the room on the guns
        cfg.isAutoFocusEnabled = true
        // the 4K camera mode keeps the picture sharp when a scope zooms in
        if let fmt = ARWorldTrackingConfiguration.recommendedVideoFormatFor4KResolution { cfg.videoFormat = fmt }
        arView.session.run(cfg, options: [.resetTracking, .removeExistingAnchors])
        arView.scene.addAnchor(cameraAnchor)
        arView.scene.addAnchor(world.root)
        overlay.scanMode = kind == .scan
        overlay.reduceFlash = app.feel.reduceFlash
        vision.interval = kind == .scan ? 0.15 : 0.12
        vision.wantEmbedding = true
        vision.search = kind == .multiplayer
        vision.wantThumbs = kind == .scan
        vision.onDetection = { [weak self] d in self?.onDetection(d) }
        if kind != .scan {
            let g = GunRig(weapon: weapon)
            cameraAnchor.addChild(g.root)
            gun = g
            if kind == .multiplayer { lastRoundSeen = app.round.round; startTraining() }
        }
        if kind == .solo { solo.reset(); showBanner("SOLO · DRONE HUNT\nDrones are flying around the room. Look around, find them, shoot.", for: 3.2) }
        app.feel.trauma.reset()
        updateSub = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] e in
            self?.update(dt: Float(min(0.1, e.deltaTime)))
        }
        publishHUD(force: true)
    }

    func stop() {
        guard running else { return }
        running = false
        updateSub?.cancel(); updateSub = nil
        arView.session.pause()
        world.clearDrones()
        arView.scene.anchors.removeAll()
    }

    // MARK: ARSessionDelegate

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        MainActor.assumeIsolated { self.onFrame(frame) }
    }

    nonisolated func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        let note: String
        switch camera.trackingState {
        case .normal: note = ""
        case .notAvailable: note = "Tracking unavailable"
        case .limited(let r):
            switch r {
            case .initializing: note = "Move the phone slowly to start tracking"
            case .excessiveMotion: note = "Slow down a little"
            case .insufficientFeatures: note = "Point at something with more detail or light"
            case .relocalizing: note = "Finding the room again…"
            @unknown default: note = "Tracking is limited"
            }
        }
        MainActor.assumeIsolated { self.trackingNote = note }
    }

    private func onFrame(_ frame: ARFrame) {
        guard running else { return }
        let m = frame.camera.transform
        if !fovSet, let g = gun, arView.bounds.height > 1 {
            // the screen shows the camera picture cropped to fill it; this is the field of view the player actually sees
            let proj = frame.camera.projectionMatrix(for: .landscapeRight, viewportSize: arView.bounds.size, zNear: 0.01, zFar: 100)
            let yScale = proj.columns.1.y
            if yScale > 0.1 { g.setCameraFov(2 * atan(1 / yScale)); fovSet = true }
        }
        camPos = V3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        camFwd = norm3(-V3(m.columns.2.x, m.columns.2.y, m.columns.2.z))
        camRight = norm3(V3(m.columns.0.x, m.columns.0.y, m.columns.0.z))
        camUp = norm3(V3(m.columns.1.x, m.columns.1.y, m.columns.1.z))
        if arView.bounds.width > 0 { displayTransform = frame.displayTransform(for: .landscapeRight, viewportSize: arView.bounds.size) }
        if kind != .solo { vision.process(frame) }
    }

    // MARK: per frame

    private func update(dt: Float) {
        guard running, let app else { return }
        let now = CACurrentMediaTime()
        let shake = app.feel.sampleShake()
        // the camera picture can't move, so the shake goes into the gun and the HUD layer
        overlay.hitMarker = max(0, overlay.hitMarker - CGFloat(dt) * 3)
        overlay.damageFlash = max(0, overlay.damageFlash - CGFloat(dt) * 2.2)

        if kind == .scan { publishHUD(); return }
        if hud.training != nil && !trainingRunning && now >= trainingUntil { hud.training = nil; showBanner("AI READY · GO!", for: 1.4) }
        // solo stops the world while paused; a room match keeps running for everyone else
        if paused && kind == .solo { publishHUD(); return }

        bloom = max(0, bloom - dt * 1.8)
        if fireHeld && weapon.auto { tryShoot() }
        if let g = gun {
            if g.reloading && now >= reloadingUntil { g.endReload() }
            // angular velocity from the change in view direction, for gun sway
            let yawRate = dot3(camFwd - prevFwd, camRight) / max(dt, 1e-3)
            let pitchRate = dot3(camFwd - prevFwd, camUp) / max(dt, 1e-3)
            prevFwd = camFwd
            g.hidden = !(myAlive)
            // phone roll against the horizon: positive when tilted to the right
            let tilt: Float = -asin(max(-1, min(1, camRight.y)))
            g.update(dt: dt, yawRate: yawRate, pitchRate: pitchRate, tilt: tilt, shake: shake)
        }
        world.update(dt: dt)

        if kind == .solo, app.players.first?.alive == true {
            let ev = solo.update(dt: dt, player: camPos, forward: camFwd)
            if ev.fired > 0 { app.sfx.play("zap", volume: 0.6) }
            if ev.rams > 0 { app.sfx.play("boom"); app.feel.explosion() }
            if ev.damage > 0, let me = app.players.first {
                app.setSoloHP(me.hp - ev.damage)
                overlay.damageFlash = 1
                app.feel.hurt(ev.damage); app.sfx.play("hurt")
                if app.players.first?.alive == false {
                    app.feel.down()
                    soloOverAt = now + 1.5
                }
            }
            world.sync(game: solo, camera: camPos, dt: dt)
        }
        if soloOverAt > 0 && now >= soloOverAt { soloOverAt = 0; app.soloOver(wave: solo.wave, score: solo.score); return }

        if myAlive {
            for kindGot in pickups.update(dt: dt, player: camPos, forward: camFwd) {
                app.sfx.play("pickup"); app.feel.pickup()
                switch kindGot {
                case .ammo:
                    let w = weapon, add = w.magSize * 2
                    reserves[w.id] = min(w.reserveStart * 2, reserves[w.id] + add)
                    showFeed("+\(add) AMMO")
                case .med:
                    if kind == .solo { app.setSoloHP((app.players.first?.hp ?? 0) + 35) } else { app.send(["t": "heal", "amt": 35]) }
                    showFeed("+35 HEALTH")
                }
            }
            world.sync(pickups: pickups)
        }

        // hold to revive a downed teammate in Clash Squad
        if reviveHeldSince > 0 {
            if let t = target, let me = app.me, t.downed, t.team == me.team, me.alive {
                let p = Float(now - reviveHeldSince) / 2.5
                hud.reviveLabel = "\(Int(min(1, p) * 100))%"
                if p >= 1 { app.send(["t": "revive", "target": t.id]); reviveHeldSince = 0; hud.reviveLabel = "REVIVE" }
            } else { hud.reviveLabel = "AIM AT\nMATE" }
        }

        // scoping: optics fill the screen, pistol and shotgun raise their iron sights; both zoom the picture
        let w0 = weapon
        let ease = CGFloat(1 - exp(-dt * 12))
        let sc: CGFloat = aiming && w0.scope ? 1 : 0
        let iron: CGFloat = aiming && !w0.scope ? 1 : 0
        overlay.scope += (sc - overlay.scope) * ease
        overlay.ironSights += (iron - overlay.ironSights) * ease
        overlay.zoomLabel = w0.zoomLabel
        overlay.sniperReticle = w0.zoom >= 8
        overlay.scopeKick *= CGFloat(exp(-dt * 10))
        let zoomAmt = max(overlay.scope, overlay.ironSights)
        let z = 1 + CGFloat(w0.zoom - 1) * zoomAmt
        // a gentle breathing drift while scoped
        let tt = CACurrentMediaTime()
        overlay.scopeSway = CGPoint(x: sin(tt * 0.9) * 3 * overlay.scope, y: sin(tt * 1.3) * 2 * overlay.scope)
        arView.transform = CGAffineTransform(translationX: overlay.scopeSway.x, y: overlay.scopeKick + overlay.scopeSway.y).scaledBy(x: z, y: z)
        gun?.root.isEnabled = myAlive && overlay.scope < 0.5
        let w = weapon
        let ads: Float = aiming ? 1 : 0
        overlay.spread = CGFloat((w.spreadHip + (w.spreadAds - w.spreadHip) * ads) * (1 + bloom))
        overlay.lowHp = myAlive && myHP <= 30
        computeArrows()
        if feedClearAt > 0 && now >= feedClearAt { feedClearAt = 0; hud.feed = "" }
        if bannerClearAt > 0 && now >= bannerClearAt { bannerClearAt = 0; hud.banner = "" }
        publishHUD()
    }

    private var myAlive: Bool { app?.me?.alive ?? (app?.players.first?.alive ?? false) }
    private var myHP: Int { app?.me?.hp ?? (app?.players.first?.hp ?? 0) }
    private var target: PlayerInfo? { app?.players.first { $0.id == identity.targetId } }

    /// Screen-edge arrows toward drones you can't see, and red ones for incoming bolts.
    private func computeArrows() {
        overlay.arrows.removeAll(keepingCapacity: true)
        overlay.markers.removeAll(keepingCapacity: true)
        let size = arView.bounds.size
        guard size.width > 0 else { return }
        func place(_ p: V3) -> (CGPoint?, CGFloat) {
            let rel = p - camPos
            let x = dot3(rel, camRight), y = dot3(rel, camUp), z = dot3(rel, camFwd)
            let angle = CGFloat(atan2(x, y))   // 0 = up, clockwise
            if z > 0.1, let sp = arView.project(p), sp.x > 30, sp.x < size.width - 30, sp.y > 30, sp.y < size.height - 30 { return (sp, angle) }
            return (nil, angle)
        }
        if kind == .solo {
            for d in solo.drones {
                let (sp, a) = place(d.pos)
                if sp == nil { overlay.arrows.append(.init(angle: a, color: d.telegraph > 0 || d.diving > 0 ? .red : .orange, danger: d.diving > 0)) }
            }
            for b in solo.bolts where len3(b.pos - camPos) < 6 {
                let (sp, a) = place(b.pos)
                if sp == nil { overlay.arrows.append(.init(angle: a, color: .red, danger: true)) }
            }
        }
        guard overlay.scope < 0.3 else { return }
        for it in pickups.items {
            let (sp, _) = place(it.pos)
            if let sp { overlay.markers.append(.init(point: sp, label: it.kind == .ammo ? "AMMO" : "HEALTH", color: it.kind == .ammo ? .yellow : .green, progress: CGFloat(it.aimed / 0.6))) }
        }
    }

    // MARK: detections (people)

    private func onDetection(_ d: Detection) {
        guard running, let app else { return }
        lastDetection = d
        overlay.bodyBox = d.body.map(imageRectToScreen)
        if kind == .scan { onScanFrame(d); return }
        overlay.bodyOk = true
        identity.update(bodyCenterX: d.body.map { $0.centerX / Float(d.imageW) }, sample: d.sample,
                        at: d.timestamp, profiles: app.profiles, present: Set(app.players.map { $0.id }), me: app.myId)
        if let t = target {
            overlay.targetName = t.downed ? "\(t.name) · DOWNED" : t.name
            overlay.targetHp = t.downed ? 0 : t.hp
            overlay.targetColor = Color(hex: Palette.of(t))
        } else { overlay.targetName = nil; overlay.targetHp = -1 }
    }

    private func imageRectToScreen(_ r: Rect) -> CGRect {
        guard let d = lastDetection else { return .zero }
        let size = arView.bounds.size
        let a = CGPoint(x: CGFloat(r.left) / CGFloat(d.imageW), y: CGFloat(r.top) / CGFloat(d.imageH)).applying(displayTransform)
        let b = CGPoint(x: CGFloat(r.right) / CGFloat(d.imageW), y: CGFloat(r.bottom) / CGFloat(d.imageH)).applying(displayTransform)
        return CGRect(x: min(a.x, b.x) * size.width, y: min(a.y, b.y) * size.height,
                      width: abs(b.x - a.x) * size.width, height: abs(b.y - a.y) * size.height)
    }

    /// The crosshair (screen centre) in analysed-image pixels.
    private func crosshairInImage(_ d: Detection) -> (Float, Float) {
        let p = CGPoint(x: 0.5, y: 0.5).applying(displayTransform.inverted())
        return (Float(p.x) * Float(d.imageW), Float(p.y) * Float(d.imageH))
    }

    // MARK: scan

    private func onScanFrame(_ d: Detection) {
        guard !scanDone else { return }
        let ok = d.body != nil && d.fullBody
        overlay.bodyOk = ok
        let total = scanPhases.reduce(0, +)
        if !ok {
            scanLastFrame = 0
            overlay.guide = d.body == nil ? "Looking for a person… (paused)" : "Step back: shoulders to knees in view (paused)"
        } else {
            if scanLastFrame != 0 { scanActive += min(250, d.timestamp - scanLastFrame) }
            scanLastFrame = d.timestamp
            if d.timestamp - scanLastSample >= 600 {
                scanLastSample = d.timestamp
                scanColors.append(d.signature ?? [Float](repeating: 0, count: Signature.size))
                if let e = d.embedding { scanEmbs.append(e) }
                // torso and legs prints from every second sample, so the profile stays small enough to send
                if scanSampleCount % 2 == 0 {
                    if let t = d.torsoEmb { scanTorso.append(t) }
                    if let l = d.legsEmb { scanLegs.append(l) }
                }
                if d.shape > 0 { scanShapes.append(d.shape) }
                if let th = d.thumb { scanThumbs.append(th) }
                scanSampleCount += 1
                app?.feel.uiTick()
            }
            var t = scanActive, phase = 0
            while phase < scanPhases.count - 1 && t >= scanPhases[phase] { t -= scanPhases[phase]; phase += 1 }
            let left = max(0, (scanPhases[phase] - t + 999) / 1000)
            let steps = ["FRONT · face the camera", "TURN · spin slowly, a full circle", "BACK · face away", "TURN · spin the other way"]
            overlay.guide = "\(steps[phase])  \(left)s"
        }
        hud.scanProgress = Float(min(scanActive, total)) / Float(total)
        hud.scanText = "STEP \(min(4, scanPhaseIndex + 1)) OF 4 · \(Int(hud.scanProgress * 100))%"
        if scanActive >= total {
            scanDone = true
            overlay.guide = ""
            hud.scanText = "AI TRAINING · far away, new light, phone in hand…"
            // "what if" copies of 12 scan pictures: far, very far, dim warm, bright cool, a phone over the face
            vision.augment(Augment.spaced(scanThumbs, 12), progress: { [weak self] f in
                guard let self else { return }
                self.hud.scanProgress = f
                self.hud.scanText = "AI TRAINING \(Int(f * 100))% · far away, new light, phone in hand"
            }, done: { [weak self] variants in
                self?.finishScanProfile(variants)
            })
        }
    }

    private func finishScanProfile(_ variants: [[Float]]) {
        let colors = scanColors.filter { $0.contains { $0 > 0 } }
        let shapes = scanShapes.sorted()
        var profile = Profile(colors: colors.isEmpty ? scanColors : colors, embs: [], appleEmbs: scanEmbs + variants,
                              appleTorso: scanTorso, appleLegs: scanLegs, shape: shapes.isEmpty ? 0 : shapes[shapes.count / 2])
        // keep the sig message under 380,000 characters: drop the oldest part prints first, then whole-body prints
        func size(_ p: Profile) -> Int { (try? JSONSerialization.data(withJSONObject: ["t": "sig", "prof": p.toJSON()]))?.count ?? 0 }
        while size(profile) > 370_000 {
            if profile.appleTorso.count > 4 { profile.appleTorso.removeFirst(); profile.appleLegs.removeFirst(min(1, profile.appleLegs.count)) }
            else if profile.appleEmbs.count > 12 { profile.appleEmbs.remove(at: profile.appleEmbs.count / 2) }
            else { break }
        }
        hud.scanProgress = 1
        hud.scanText = "TRAINING COMPLETE ✓  The game knows you from \(scanColors.count) views and \(variants.count) practice looks."
        app?.finishScan(profile)
    }

    // MARK: match-start AI training

    /// Works out each player's score scale from everyone's scan. Runs at the start and again when a scan arrives mid-match.
    func startTraining(quiet: Bool = false) {
        guard kind == .multiplayer, let app else { return }
        let profiles = app.profiles
        if !quiet {
            hud.training = 0
            trainingUntil = CACurrentMediaTime() + 1.6
        }
        trainingRunning = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let cal = Trainer.train(profiles) { f in
                Task { @MainActor [weak self] in if self?.hud.training != nil { self?.hud.training = f } }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.identity.calib = cal
                self.trainingRunning = false
                if !quiet { self.hud.training = 1 }
            }
        }
    }

    /// A player's scan arrived or changed during the match.
    func profilesChanged() { if kind == .multiplayer && hud.training == nil { startTraining(quiet: true) } }

    // MARK: pause

    func setPaused(_ p: Bool) {
        paused = p
        hud.paused = p
        if p { fireHeld = false; reviveHeldSince = 0 }
        app?.feel.uiTick()
    }

    func restartSolo() {
        guard kind == .solo, let app else { return }
        solo.reset(); pickups.reset(); world.clearDrones()
        for w in Arsenal.all { mags[w.id] = w.magSize; reserves[w.id] = w.reserveStart }
        app.setSoloHP(Rules.maxHP)
        soloOverAt = 0
        setPaused(false)
        showBanner("SOLO · DRONE HUNT\nNew run. Find the drones and shoot them down.", for: 2.4)
    }

    private var scanPhaseIndex: Int {
        var t = scanActive, phase = 0
        while phase < scanPhases.count - 1 && t >= scanPhases[phase] { t -= scanPhases[phase]; phase += 1 }
        return phase
    }

    // MARK: inputs

    func fireDown() { fireHeld = true; triggerUsed = false; tryShoot() }
    func fireUp() { fireHeld = false }
    func reviveDown() { reviveHeldSince = CACurrentMediaTime() }
    func reviveUp() { reviveHeldSince = 0; hud.reviveLabel = "REVIVE" }

    func toggleAim() {
        guard CACurrentMediaTime() >= reloadingUntil else { return }
        aiming.toggle()
        identity.zoomChangedAt = nowMs()   // the picture jumps with the zoom: that is not a new person
        gun?.aiming = aiming
        hud.aiming = aiming
        app?.feel.uiTick()
    }

    func switchWeapon() {
        guard let app else { return }
        reloadingUntil = 0; reloadToken += 1
        app.weaponIdx = (app.weaponIdx + 1) % Arsenal.all.count
        gun?.setWeapon(weapon)
        if aiming { toggleAim() }
        nextShotAt = CACurrentMediaTime() + 0.35
        app.sfx.play("switch")
        publishHUD(force: true)
    }

    private func tryShoot() {
        guard let app, let g = gun else { return }
        let now = CACurrentMediaTime()
        guard myAlive, !paused, hud.training == nil, now >= reloadingUntil, now >= nextShotAt else { return }
        if kind == .multiplayer && (app.phase != "match" || (app.mode == "teams" && app.round.intermissionMs > 0)) { return }
        let w = weapon
        if !w.auto && triggerUsed { return }
        if mags[w.id] <= 0 {
            app.sfx.play("empty"); app.feel.empty(); triggerUsed = true; nextShotAt = now + 0.25
            reload(); return
        }
        triggerUsed = true
        nextShotAt = now + w.shotInterval
        mags[w.id] -= 1
        app.sfx.gun(w.sound)
        app.feel.shot(w.sound)
        g.fire()
        if aiming && w.scope { overlay.scopeKick -= CGFloat(w.recoilPitch) * 3 }
        let muzzle = g.muzzleWorld()
        let ads: Float = aiming ? 1 : 0
        let spread = (w.spreadHip + (w.spreadAds - w.spreadHip) * ads) * (1 + bloom)
        bloom = min(1.2, bloom + (w.auto ? 0.12 : 0.25))
        let tanHalf: Float = 0.47   // tan(half the camera's vertical field of view), about 50 degrees in landscape

        if kind == .solo {
            var killed = false, anyHit = false
            for _ in 0..<w.pellets {
                let a = Float.random(in: 0..<(2 * .pi)), r = Float.random(in: 0...1).squareRoot() * spread
                let dir = aimDir(a, r, tanHalf, flipY: false)
                let res = solo.shoot(origin: camPos, dir: dir, damage: w.damage)
                let end = res.map { camPos + dir * $0.distance } ?? camPos + dir * 30
                world.tracer(from: muzzle, to: end, hit: res?.hitDrone == true)
                if let res { anyHit = true; world.spark(at: end); if res.killed { killed = true } }
            }
            if anyHit { app.sfx.play("hit", volume: 0.8); app.feel.hitLanded(); overlay.hitMarker = 1; overlay.hitKill = killed }
            if killed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.app?.sfx.play("boom"); self?.app?.feel.explosion() }
            }
        } else {
            let d = lastDetection
            let fresh = d.map { nowMs() - $0.timestamp < 400 } ?? false
            let body = fresh ? d?.body : nil
            let t = target
            let me = app.me
            let teammate = t != nil && app.mode == "teams" && t?.team == me?.team
            var hits = 0
            let (cx, cy) = d.map(crosshairInImage) ?? (320, 240)
            let ih = Float(d?.imageH ?? 480)
            let dist: Float = body.map { max(1.5, min(25, 1.6 / max(0.05, $0.height / ih))) } ?? 25
            for _ in 0..<w.pellets {
                let a = Float.random(in: 0..<(2 * .pi)), r = Float.random(in: 0...1).squareRoot() * spread
                let px = cx + cos(a) * r * ih, py = cy + sin(a) * r * ih
                // far players are tiny: every body gets at least 1.2% of the picture as padding
                let iw = Float(d?.imageW ?? 640)
                let inBody = body.map { $0.inset(-max($0.width * 0.12, iw * 0.012), -max($0.height * 0.04, ih * 0.012)).contains(px, py) } ?? false
                let hit = inBody && t != nil && (t!.alive || t!.downed) && !teammate
                if hit { hits += 1 }
                let dir = aimDir(a, r, tanHalf, flipY: true)
                let end = camPos + dir * dist
                world.tracer(from: muzzle, to: end, hit: hit)
                if hit { world.spark(at: end) }
            }
            if hits > 0, let t {
                app.send(["t": "shot", "target": t.id, "dmg": hits * w.damage])
                app.sfx.play("hit", volume: 0.8); app.feel.hitLanded(); overlay.hitMarker = 1; overlay.hitKill = false
            }
        }
        if mags[w.id] == 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.reload() } }
        publishHUD(force: true)
    }

    /// A pellet's direction: the view direction pushed sideways by its random spread.
    private func aimDir(_ a: Float, _ r: Float, _ tanHalf: Float, flipY: Bool) -> V3 {
        let k: Float = r * 2 * tanHalf
        let sx: Float = cos(a) * k
        let sy: Float = (flipY ? -sin(a) : sin(a)) * k
        let side: V3 = camRight * sx
        let up: V3 = camUp * sy
        return norm3(camFwd + side + up)
    }

    func reload() {
        guard let app else { return }
        let now = CACurrentMediaTime()
        let w = weapon
        if now < reloadingUntil || mags[w.id] == w.magSize || reserves[w.id] == 0 { return }
        if aiming { toggleAim() }
        reloadingUntil = now + Double(w.reloadMs) / 1000
        reloadToken += 1
        let token = reloadToken
        gun?.beginReload(seconds: Float(w.reloadMs) / 1000)
        for cue in w.reloadCues {
            DispatchQueue.main.asyncAfter(deadline: .now() + cue.at * Double(w.reloadMs) / 1000) { [weak self] in
                guard let self, self.reloadToken == token, self.running else { return }
                switch cue.kind {
                case .magOut: app.sfx.play("magout")
                case .magIn: app.sfx.play("magin")
                case .rack: app.sfx.play("rack")
                case .shell: app.sfx.play("shell")
                }
                app.feel.reload(cue.kind)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(w.reloadMs) / 1000) { [weak self] in
            guard let self, self.reloadToken == token else { return }
            let take = min(w.magSize - self.mags[w.id], self.reserves[w.id])
            self.mags[w.id] += take; self.reserves[w.id] -= take
            self.gun?.endReload()
            self.publishHUD(force: true)
        }
        publishHUD(force: true)
    }

    // MARK: network events (multiplayer)

    func onHit(by: Int, target: Int, hp: Int, kill: Bool, dmg: Int) {
        guard let app else { return }
        if target == app.myId {
            overlay.damageFlash = 1
            if kill { app.feel.down() } else { app.feel.hurt(dmg) }
            app.sfx.play("hurt", volume: 0.9)
        }
        if by == app.myId && kill { overlay.hitMarker = 1; overlay.hitKill = true; app.sfx.play("kill"); app.feel.kill() }
        if kill, let s = app.players.first(where: { $0.id == by }), let v = app.players.first(where: { $0.id == target }) {
            showFeed("\(s.name)  ✖  \(v.name)")
        }
    }

    func onRevived(by: Int, target: Int) {
        guard let app else { return }
        let a = app.players.first { $0.id == by }?.name ?? "?", b = app.players.first { $0.id == target }?.name ?? "?"
        showFeed("\(a) revived \(b)")
        if target == app.myId || by == app.myId { app.sfx.play("pickup"); app.feel.revived() }
    }

    func onRoundState(prev: RoundInfo, now r: RoundInfo) {
        guard let app, app.mode == "teams" else { return }
        if r.intermissionMs > 0 {
            let winner = r.lastWinner == 0 ? "TEAM RED" : (r.lastWinner == 1 ? "TEAM BLUE" : "NOBODY")
            hud.banner = "ROUND \(r.round) · \(winner) WINS\nRED \(r.s0) : \(r.s1) BLUE\nNext round in \(r.intermissionMs / 1000 + 1)"
            bannerClearAt = 0
            if prev.intermissionMs == 0 { app.sfx.play("round") }
        } else if r.round != lastRoundSeen {
            lastRoundSeen = r.round
            mags = Arsenal.all.map { $0.magSize }; reserves = Arsenal.all.map { $0.reserveStart }
            showBanner("ROUND \(r.round)\nFIGHT!", for: 1.6)
            app.sfx.play("round")
        }
    }

    private func showFeed(_ s: String) { hud.feed = s; feedClearAt = CACurrentMediaTime() + 3.5 }
    private func showBanner(_ s: String, for secs: Double) { hud.banner = s; bannerClearAt = CACurrentMediaTime() + secs }

    // MARK: HUD

    private func publishHUD(force: Bool = false) {
        let now = CACurrentMediaTime()
        guard force || now - lastHudAt > 0.1, let app else { return }
        lastHudAt = now
        var h = hud
        h.trackingNote = trackingNote
        if kind == .scan { if h != hud { hud = h }; return }
        let w = weapon
        let me = app.me ?? app.players.first
        h.hp = me?.hp ?? 0
        h.color = me.map(Palette.of) ?? 0xFFFFFF
        h.mag = mags[w.id]; h.magSize = w.magSize; h.reserve = reserves[w.id]
        h.reloading = now < reloadingUntil
        h.weaponName = w.name; h.weaponType = w.type
        h.aiming = aiming
        h.zoomLabel = w.zoomLabel
        let secs = app.timeLeft / 1000
        let clock = String(format: "%d:%02d", secs / 60, secs % 60)
        switch kind {
        case .solo: h.info = "WAVE \(solo.wave)   ·   SCORE \(solo.score)   ·   DRONES \(solo.drones.count)"
        default:
            h.info = app.mode == "teams"
                ? "ROUND \(app.round.round)  \(clock)   RED \(app.round.s0) : \(app.round.s1) BLUE   ·   K \(me?.kills ?? 0)"
                : "\(clock)   ·   KILLS \(me?.kills ?? 0)   DEATHS \(me?.deaths ?? 0)"
        }
        if let m = me, !m.alive {
            let ms = nowMs()
            if kind == .solo { h.dead = "DESTROYED" }
            else if app.mode == "teams" && m.downed { h.dead = "DOWNED\nA teammate can revive you · \(max(0, m.bleedAt - ms) / 1000 + 1)s" }
            else if app.mode == "teams" { h.dead = "ELIMINATED\nWait for the next round" }
            else { h.dead = "ELIMINATED\nRespawn in \(max(0, m.respawnAt - ms) / 1000 + 1)" }
        } else { h.dead = "" }
        if h != hud { hud = h }
    }
}
