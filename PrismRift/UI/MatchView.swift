import RealityKit
import SwiftUI

struct ARContainer: UIViewRepresentable {
    let match: MatchController
    func makeUIView(context: Context) -> ARView { match.arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

/// Ring-style touch button. Fires on touch down (not on release), so shooting feels instant.
struct HoldButton: View {
    let title: String
    var color: Color = .white
    var size: CGFloat = 96
    var active = false
    let down: () -> Void
    var up: () -> Void = {}
    @State private var pressed = false
    var body: some View {
        ZStack {
            Circle().fill(active ? color.opacity(0.45) : Color.black.opacity(pressed ? 0.5 : 0.32))
            Circle().stroke(color, lineWidth: pressed ? 5 : 3)
            Text(title).font(Theme.label(size > 90 ? 16 : 11, .black)).foregroundStyle(.white).multilineTextAlignment(.center)
        }
        .frame(width: size, height: size)
        .scaleEffect(pressed ? 0.92 : 1)
        .animation(.spring(response: 0.15, dampingFraction: 0.5), value: pressed)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !pressed { pressed = true; down() } }
            .onEnded { _ in pressed = false; up() })
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }
}

struct MatchView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var match: MatchController

    var body: some View {
        let h = match.hud
        ZStack {
            ARContainer(match: match).ignoresSafeArea()
            OverlayCanvas(state: match.overlay).ignoresSafeArea().allowsHitTesting(false)
            // HUD: critical items stay inside the safe area (notch / Dynamic Island / home indicator)
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        HealthBar(hp: h.hp, color: Color(hex: h.color)).frame(width: 220, height: 30)
                        Text(h.info).font(Theme.label(12, .heavy)).foregroundStyle(.white).shadow(color: .black, radius: 3)
                        if !h.trackingNote.isEmpty {
                            Text(h.trackingNote).font(Theme.label(11, .heavy)).foregroundStyle(Theme.gold).shadow(color: .black, radius: 3)
                        }
                    }
                    Spacer()
                    Text(h.feed).font(Theme.label(15, .black)).foregroundStyle(.white).shadow(color: .black, radius: 4)
                    Spacer()
                    AmmoPanel(h: h)
                    Button { match.setPaused(true) } label: {
                        Image(systemName: "pause.fill").font(.system(size: 16, weight: .black)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(Circle().fill(Color.black.opacity(0.35)))
                    }
                    .accessibilityLabel("Pause")
                }
                Spacer()
                HStack(alignment: .bottom) {
                    VStack(spacing: 14) {
                        HoldButton(title: h.aiming ? "UNSCOPE" : "SCOPE\n\(h.zoomLabel)", color: Color(hex: 0x2E9BFF), size: 96, active: h.aiming) { match.toggleAim() }
                        if app.mode == "teams" && match.kind == .multiplayer {
                            HoldButton(title: h.reviveLabel, color: Color(hex: 0x7CFF4F), size: 74, down: { match.reviveDown() }, up: { match.reviveUp() })
                        }
                    }
                    Spacer()
                    HStack(alignment: .bottom, spacing: 14) {
                        HoldButton(title: "SWAP", color: Theme.gold, size: 62) { match.switchWeapon() }
                        HoldButton(title: "RELOAD", size: 62) { match.reload() }
                        HoldButton(title: "FIRE", color: Color(hex: 0xFF3B5C), size: 116, down: { match.fireDown() }, up: { match.fireUp() })
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            if !h.banner.isEmpty {
                Text(h.banner).font(Theme.display(24)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .shadow(color: .black, radius: 8).padding(18)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.35)))
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if !h.dead.isEmpty {
                ZStack {
                    Color(red: 0.3, green: 0, blue: 0.08).opacity(0.6).ignoresSafeArea()
                    Text(h.dead).font(Theme.display(28)).foregroundStyle(.white).multilineTextAlignment(.center)
                }
                .allowsHitTesting(false)
            }
            if let t = h.training {
                TrainingScreen(progress: t, players: max(0, app.players.count - 1))
            }
            if h.paused {
                PauseMenu(match: match)
            }
        }
        .animation(.easeOut(duration: 0.18), value: h.banner)
    }
}

struct HealthBar: View {
    let hp: Int
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Slant(skew: 8).fill(Color.black.opacity(0.5))
                Slant(skew: 8).fill(hp <= 30 ? Color(hex: 0xFF3B3B) : color)
                    .frame(width: max(0, g.size.width * CGFloat(hp) / CGFloat(Rules.maxHP)))
                    .animation(.easeOut(duration: 0.25), value: hp)
                Slant(skew: 8).stroke(Color.white.opacity(0.6), lineWidth: 1.5)
                HStack {
                    Image(systemName: "plus").font(.system(size: 12, weight: .black))
                    Text("\(hp)").font(Theme.label(15, .black)).monospacedDigit()
                }
                .foregroundStyle(.white).padding(.leading, 14).shadow(color: .black, radius: 2)
            }
        }
        .accessibilityElement().accessibilityLabel("Health \(hp)")
    }
}

struct AmmoPanel: View {
    let h: HUDState
    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(h.reloading ? "--" : "\(h.mag)").font(Theme.display(34)).monospacedDigit()
                    .foregroundStyle(h.mag == 0 ? Color(hex: 0xFF3B3B) : (Float(h.mag) / Float(max(1, h.magSize)) < 0.25 ? Theme.gold : .white))
                Text("/ \(h.reserve)").font(Theme.label(15, .heavy)).foregroundStyle(Theme.text2).monospacedDigit()
            }
            Text(h.reloading ? "RELOADING…" : h.weaponName).font(Theme.label(11, .black)).foregroundStyle(h.reloading ? Theme.gold : .white)
        }
        .shadow(color: .black, radius: 3)
        .padding(.trailing, 6)
        .accessibilityElement().accessibilityLabel("\(h.weaponName), \(h.mag) of \(h.magSize), \(h.reserve) spare")
    }
}

/// Crosshair, hit markers, damage vignette, scope, edge arrows and the target nameplate, drawn every frame.
struct OverlayCanvas: View {
    let state: OverlayState
    var body: some View {
        TimelineView(.animation) { _ in
            Canvas { ctx, size in draw(&ctx, size) }
        }
    }

    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let s = state
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        // body box (scan and multiplayer)
        if let b = s.bodyBox, b.width > 4 {
            let col: Color = s.scanMode ? (s.bodyOk ? .green : .orange) : (s.targetName != nil ? s.targetColor : .white.opacity(0.5))
            corners(&ctx, b, col)
            if let n = s.targetName, !s.scanMode {
                let text = Text(n + (s.targetHp >= 0 ? "  \(s.targetHp)" : "")).font(Theme.label(14, .black)).foregroundColor(s.targetColor)
                ctx.draw(text, at: CGPoint(x: b.midX, y: max(14, b.minY - 14)))
            }
        }
        if s.scanMode {
            if !s.guide.isEmpty { ctx.draw(Text(s.guide).font(Theme.label(18, .black)).foregroundColor(.white), at: CGPoint(x: c.x, y: 40)) }
            return
        }
        // full-screen scope: everything outside the lens is the scope tube
        if s.scope > 0.02 {
            let k = s.scope
            let r = min(size.width, size.height) * (0.30 + 0.17 * k)
            let cc = CGPoint(x: c.x + s.scopeSway.x * 0.4, y: c.y + s.scopeSway.y * 0.4)
            var outside = Path(CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40))
            outside.addEllipse(in: CGRect(x: cc.x - r, y: cc.y - r, width: r * 2, height: r * 2))
            ctx.fill(outside, with: .color(.black.opacity(Double(k))), style: FillStyle(eoFill: true))
            // lens edge shading and rim
            let lens = Path(ellipseIn: CGRect(x: cc.x - r, y: cc.y - r, width: r * 2, height: r * 2))
            ctx.fill(lens, with: .radialGradient(Gradient(colors: [.clear, .clear, .black.opacity(0.55 * Double(k))]),
                                                 center: cc, startRadius: 0, endRadius: r))
            ctx.stroke(lens, with: .color(Color(white: 0.12).opacity(Double(k))), lineWidth: 6)
            if s.sniperReticle {
                // fine cross with thick outer posts and range ticks
                var fine = Path()
                fine.move(to: CGPoint(x: cc.x - r * 0.55, y: cc.y)); fine.addLine(to: CGPoint(x: cc.x + r * 0.55, y: cc.y))
                fine.move(to: CGPoint(x: cc.x, y: cc.y - r * 0.55)); fine.addLine(to: CGPoint(x: cc.x, y: cc.y + r * 0.55))
                ctx.stroke(fine, with: .color(.black.opacity(Double(k))), lineWidth: 1.2)
                var posts = Path()
                posts.move(to: CGPoint(x: cc.x - r, y: cc.y)); posts.addLine(to: CGPoint(x: cc.x - r * 0.55, y: cc.y))
                posts.move(to: CGPoint(x: cc.x + r * 0.55, y: cc.y)); posts.addLine(to: CGPoint(x: cc.x + r, y: cc.y))
                posts.move(to: CGPoint(x: cc.x, y: cc.y + r * 0.55)); posts.addLine(to: CGPoint(x: cc.x, y: cc.y + r))
                ctx.stroke(posts, with: .color(.black.opacity(Double(k))), lineWidth: 5)
                for i in 1...4 {
                    let d = r * 0.11 * CGFloat(i)
                    var t = Path()
                    t.move(to: CGPoint(x: cc.x - 5, y: cc.y + d)); t.addLine(to: CGPoint(x: cc.x + 5, y: cc.y + d))
                    t.move(to: CGPoint(x: cc.x + d, y: cc.y - 5)); t.addLine(to: CGPoint(x: cc.x + d, y: cc.y + 5))
                    t.move(to: CGPoint(x: cc.x - d, y: cc.y - 5)); t.addLine(to: CGPoint(x: cc.x - d, y: cc.y + 5))
                    ctx.stroke(t, with: .color(.black.opacity(Double(k))), lineWidth: 1.2)
                }
                ctx.fill(Path(ellipseIn: CGRect(x: cc.x - 2, y: cc.y - 2, width: 4, height: 4)), with: .color(.red.opacity(Double(k))))
            } else {
                // combat optic: lit chevron and dot
                var chev = Path()
                chev.move(to: CGPoint(x: cc.x - 9, y: cc.y + 9)); chev.addLine(to: CGPoint(x: cc.x, y: cc.y)); chev.addLine(to: CGPoint(x: cc.x + 9, y: cc.y + 9))
                ctx.stroke(chev, with: .color(Color(red: 1, green: 0.15, blue: 0.1).opacity(Double(k))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: cc.x - 2, y: cc.y - 2, width: 4, height: 4)), with: .color(Color(red: 1, green: 0.15, blue: 0.1).opacity(Double(k))))
                var ring = Path()
                ring.addEllipse(in: CGRect(x: cc.x - r * 0.42, y: cc.y - r * 0.42, width: r * 0.84, height: r * 0.84))
                ctx.stroke(ring, with: .color(Color(red: 1, green: 0.15, blue: 0.1).opacity(0.5 * Double(k))), lineWidth: 1.2)
            }
            ctx.draw(Text(s.zoomLabel).font(Theme.label(14, .black)).foregroundColor(.white.opacity(0.85 * Double(k))),
                     at: CGPoint(x: cc.x + r * 0.72, y: cc.y + r * 0.72))
        }
        // crosshair: a single dot (hidden when looking through a scope or iron sights)
        let dotAlpha = Double(max(0, 1 - max(s.scope, s.ironSights) * 2))
        if dotAlpha > 0 {
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(.black.opacity(0.45 * dotAlpha)))
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 2.2, y: c.y - 2.2, width: 4.4, height: 4.4)), with: .color(.white.opacity(dotAlpha)))
        }
        // hit marker
        if s.hitMarker > 0 {
            let k = s.hitMarker, a: CGFloat = 8 + (1 - k) * 6
            var x = Path()
            let diag: [(CGFloat, CGFloat)] = [(1, 1), (-1, 1), (1, -1), (-1, -1)]
            for (dx, dy) in diag {
                x.move(to: CGPoint(x: c.x + dx * a, y: c.y + dy * a)); x.addLine(to: CGPoint(x: c.x + dx * (a + 9), y: c.y + dy * (a + 9)))
            }
            ctx.stroke(x, with: .color((s.hitKill ? Color.red : .white).opacity(Double(k))), lineWidth: 3)
        }
        // pickups in view
        for m in s.markers {
            ctx.draw(Text(m.label).font(Theme.label(11, .black)).foregroundColor(m.color), at: CGPoint(x: m.point.x, y: m.point.y - 26))
            if m.progress > 0 {
                var ring = Path()
                ring.addArc(center: m.point, radius: 20, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * Double(min(1, m.progress))), clockwise: false)
                ctx.stroke(ring, with: .color(m.color), lineWidth: 3)
            }
        }
        // edge arrows toward drones and incoming bolts you can't see
        let inset: CGFloat = 46
        for a in s.arrows {
            let dx = sin(a.angle), dy = -cos(a.angle)
            let sx = (size.width / 2 - inset) / max(0.001, abs(dx)), sy = (size.height / 2 - inset) / max(0.001, abs(dy))
            let t = min(sx, sy)
            let pt = CGPoint(x: c.x + dx * t, y: c.y + dy * t)
            var tri = Path()
            let len: CGFloat = a.danger ? 22 : 16
            tri.move(to: CGPoint(x: pt.x + dx * len, y: pt.y + dy * len))
            tri.addLine(to: CGPoint(x: pt.x - dy * len * 0.6, y: pt.y + dx * len * 0.6))
            tri.addLine(to: CGPoint(x: pt.x + dy * len * 0.6, y: pt.y - dx * len * 0.6))
            tri.closeSubpath()
            ctx.fill(tri, with: .color(a.color))
            ctx.stroke(tri, with: .color(.black.opacity(0.6)), lineWidth: 1)
        }
        // damage and low-health vignette
        let dmg = s.reduceFlash ? s.damageFlash * 0.45 : s.damageFlash
        let pulse: Double = sin(Date().timeIntervalSinceReferenceDate * 5)
        let low: Double = s.lowHp ? 0.25 + 0.15 * pulse : 0
        let v = max(Double(dmg) * 0.6, low)
        if v > 0.01 {
            let g = Gradient(colors: [.clear, Color.red.opacity(v)])
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .radialGradient(g, center: c, startRadius: size.height * 0.35, endRadius: size.width * 0.62))
        }
    }

    private func corners(_ ctx: inout GraphicsContext, _ b: CGRect, _ col: Color) {
        let l = min(b.width, b.height) * 0.2
        var p = Path()
        let cs: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(b.minX, b.minY, 1, 1), (b.maxX, b.minY, -1, 1), (b.minX, b.maxY, 1, -1), (b.maxX, b.maxY, -1, -1)]
        for (x, y, sx, sy) in cs {
            p.move(to: CGPoint(x: x + sx * l, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + sy * l))
        }
        ctx.stroke(p, with: .color(col), lineWidth: 3)
    }
}

struct ScanView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var match: MatchController
    var body: some View {
        ZStack {
            ARContainer(match: match).ignoresSafeArea()
            OverlayCanvas(state: match.overlay).ignoresSafeArea().allowsHitTesting(false)
            VStack {
                HStack {
                    Button { app.cancelScan() } label: {
                        Label("CANCEL", systemImage: "xmark").font(Theme.label(13, .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 14).frame(height: 44).background(Capsule().fill(Color.black.opacity(0.4)))
                    }
                    Spacer()
                }
                Spacer()
                VStack(alignment: .leading, spacing: 8) {
                    Text("BODY SCAN · hand your phone to a friend").font(Theme.label(12, .heavy)).foregroundStyle(Theme.text2)
                    Text(match.hud.scanText.isEmpty ? "Stand 2–3 m away, whole body in view" : match.hud.scanText)
                        .font(Theme.label(16, .black)).foregroundStyle(.white)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.15))
                            Capsule().fill(Theme.accent).frame(width: g.size.width * CGFloat(match.hud.scanProgress))
                        }
                    }
                    .frame(height: 10)
                }
                .padding(16)
                .frame(maxWidth: 520)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.55)))
            }
            .padding(12)
        }
    }
}


/// Match-start loading screen while each phone learns how to tell the players apart. Firing is blocked meanwhile.
struct TrainingScreen: View {
    let progress: Float
    let players: Int
    var body: some View {
        ZStack {
            Color(hex: 0x050B1C).opacity(0.88).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "brain.head.profile").font(.system(size: 40, weight: .bold)).foregroundStyle(Theme.accent)
                Text("AI TRAINING").font(Theme.display(32)).foregroundStyle(.white)
                Text(players == 1 ? "Learning to recognise your opponent: far away, in new light, with a phone in hand."
                                  : "Learning to tell \(players) players apart: far away, in new light, with a phone in hand.")
                    .font(Theme.body(14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center).frame(maxWidth: 440)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(LinearGradient(colors: [Theme.accent, Color(hex: 0x2E9BFF)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 320 * CGFloat(max(0.04, min(1, progress))))
                }
                .frame(width: 320, height: 10)
                .animation(.easeOut(duration: 0.25), value: progress)
                Text("\(Int(progress * 100))%").font(Theme.label(13, .black)).foregroundStyle(.white)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("AI training, \(Int(progress * 100)) percent")
    }
}

/// Pause: resume, shake and vibration strength, leave. Solo freezes the game and can restart the run.
struct PauseMenu: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var match: MatchController
    var body: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                Text("PAUSED").font(Theme.display(28)).foregroundStyle(.white)
                Text(match.kind == .solo ? "The drones are frozen until you resume." : "The match keeps running for everyone else while this is open.")
                    .font(Theme.body(13)).foregroundStyle(Theme.text2)
                Text("SHAKE AND VIBRATION").font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2)
                HStack(spacing: 8) {
                    ForEach(0..<3) { i in
                        Button { app.feelPreset = i; app.feel.uiTick() } label: {
                            Text(Feel.presetNames[i]).font(Theme.label(10, .heavy)).multilineTextAlignment(.center)
                                .foregroundStyle(app.feelPreset == i ? .black : .white)
                                .padding(8).frame(maxWidth: .infinity, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: 10).fill(app.feelPreset == i ? Theme.accent : Color.white.opacity(0.1)))
                        }
                        .accessibilityAddTraits(app.feelPreset == i ? .isSelected : [])
                    }
                }
                HStack(spacing: 12) {
                    GhostButton(title: match.kind == .solo ? "QUIT" : "LEAVE MATCH", height: 48) { match.setPaused(false); app.quitMatch() }
                    if match.kind == .solo {
                        GhostButton(title: "RESTART", height: 48) { match.restartSolo() }
                    }
                    SlantButton(title: "RESUME", height: 52, font: Theme.display(20)) { match.setPaused(false) }
                }
            }
            .padding(22)
            .frame(width: 520)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.navy))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.18)))
        }
    }
}
