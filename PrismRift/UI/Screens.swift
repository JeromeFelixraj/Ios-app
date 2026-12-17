import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        ZStack {
            switch app.screen {
            case .home: HomeView()
            case .armory: ArmoryView()
            case .howTo: HowToView()
            case .lobby: LobbyView()
            case .scan: if let m = app.match { ScanView(match: m) }
            case .match: if let m = app.match { MatchView(match: m) }
            case .results: ResultsView()
            case .soloResults: SoloResultsView()
            }
            if app.reconnecting {
                VStack(spacing: 4) {
                    Text("CONNECTION LOST").font(Theme.display(20)).foregroundStyle(.white)
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("Reconnecting…").font(Theme.label(13, .heavy)).foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(hex: 0xB3261E).opacity(0.92)))
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
            }
            if let t = app.toast {
                VStack {
                    Text(t).font(Theme.label(14, .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .background(Capsule().fill(Color.black.opacity(0.8)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.2)))
                        .padding(.top, 10)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toast)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
    }
}

// MARK: - Armory

struct ArmoryView: View {
    @EnvironmentObject var app: AppModel
    @State private var showSettings = false
    @State private var selected = 2
    var body: some View {
        let w = Arsenal.all[selected]
        ZStack {
            GameBackground()
            VStack(spacing: 0) {
                TopBar(showSettings: $showSettings)
                HStack(spacing: 14) {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(Arsenal.all) { g in
                                Button { selected = g.id; app.sfx.play("switch"); app.feel.uiTick() } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(g.name).font(Theme.label(13, .black)).foregroundStyle(.white)
                                            Text(g.type.uppercased()).font(Theme.label(9, .heavy)).foregroundStyle(Theme.text2)
                                        }
                                        Spacer()
                                        if g.id == app.weaponIdx { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                                    }
                                    .padding(.horizontal, 14).frame(height: 46)
                                    .background(Slant(skew: 8).fill(g.id == selected ? Color.white.opacity(0.22) : Color.black.opacity(0.3)))
                                    .overlay(Slant(skew: 8).stroke(g.id == selected ? Theme.gold : Color.white.opacity(0.12), lineWidth: g.id == selected ? 2 : 1))
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .frame(width: 210)
                    GunShowcase(model: w.model).frame(maxWidth: .infinity, maxHeight: .infinity)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(w.name).font(Theme.display(24)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                        Text(w.type.uppercased()).font(Theme.label(11, .heavy)).foregroundStyle(Theme.gold)
                        StatBar(label: "DAMAGE", value: w.statDamage)
                        StatBar(label: "FIRE RATE", value: w.statRate)
                        StatBar(label: "ACCURACY", value: w.statRange)
                        StatBar(label: "MAGAZINE", value: w.statMag)
                        Text("\(w.damage)\(w.pellets > 1 ? " × \(w.pellets)" : "") dmg · \(w.rpm) rpm · \(w.magSize) rounds · \(String(format: "%.1f", Double(w.reloadMs) / 1000)) s reload\(w.scope ? " · \(w.zoomLabel) scope" : " · iron sights")")
                            .font(Theme.body(11)).foregroundStyle(Theme.text2)
                        Spacer()
                        SlantButton(title: selected == app.weaponIdx ? "EQUIPPED" : "EQUIP", height: 52, font: Theme.display(20),
                                    enabled: selected != app.weaponIdx) {
                            app.weaponIdx = selected; app.sfx.play("rack"); app.feel.reload(.rack)
                        }
                    }
                    .frame(width: 250)
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            if showSettings { SettingsPanel(show: $showSettings) }
        }
        .onAppear { selected = app.weaponIdx }
    }
}

// MARK: - How to play

struct HowToView: View {
    @EnvironmentObject var app: AppModel
    @State private var showSettings = false
    private let steps: [(String, String, String)] = [
        ("wifi", "LOCAL OR ONLINE", "Indoors: everyone on one Wi-Fi or hotspot, no internet needed. Large area: an online room over mobile data. iPhones and Android phones share rooms."),
        ("person.3.fill", "CREATE OR JOIN", "One player picks a mode and taps Create room. The others type the 7-letter code and tap Join room."),
        ("figure.stand", "SCAN YOUR BODY", "A friend holds your phone and films you: front, a slow turn, back, another turn. The game learns your clothes."),
        ("scope", "FIGHT", "Aim the crosshair at a player and fire. Pick up yellow ammo and green health crystals by walking to them or aiming at them."),
    ]
    var body: some View {
        ZStack {
            GameBackground()
            VStack(spacing: 0) {
                TopBar(showSettings: $showSettings)
                HStack(spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("\(i + 1)").font(Theme.display(30)).foregroundStyle(Theme.gold)
                                Spacer()
                                Image(systemName: s.0).font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
                            }
                            Text(s.1).font(Theme.label(15, .black)).foregroundStyle(.white)
                            Text(s.2).font(Theme.body(13)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.35)))
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.15)))
                    }
                }
                .padding(.vertical, 14)
                Text("Solo: drones fly around the room. Turn around to find them; arrows at the screen edge point to drones you can't see. Shoot their red bolts out of the air.")
                    .font(Theme.body(12)).foregroundStyle(Theme.text2).padding(.bottom, 4)
                // required by the CC BY 4.0 licence of the arms model
                Text("Gloved arms based on \"FPS AK-74m animations\" by Cransh (sketchfab.com/ccransh), CC BY 4.0.")
                    .font(Theme.body(10)).foregroundStyle(Theme.text2.opacity(0.8)).padding(.bottom, 6)
            }
            .padding(.horizontal, 12)
            if showSettings { SettingsPanel(show: $showSettings) }
        }
    }
}

// MARK: - Lobby

struct LobbyView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        ZStack {
            GameBackground()
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Button { app.leaveRoom() } label: {
                        Label("LEAVE", systemImage: "chevron.left").font(Theme.label(13, .heavy)).foregroundStyle(.white).frame(minHeight: 44)
                    }
                    Text(app.mode == "teams" ? "CLASH SQUAD" : "FREE FOR ALL").font(Theme.display(26)).foregroundStyle(.white)
                    Label(app.online ? "ONLINE ROOM" : "LOCAL ROOM", systemImage: app.online ? "antenna.radiowaves.left.and.right" : "wifi")
                        .font(Theme.label(11, .heavy)).foregroundStyle(app.online ? Color(hex: 0x6CC0FF) : Theme.accent)
                    Text("ROOM CODE").font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2)
                    Text(app.roomCode.isEmpty ? "…" : app.roomCode).font(.system(size: 44, weight: .black, design: .monospaced)).foregroundStyle(Theme.accent)
                        .textSelection(.enabled)
                    Text(app.online ? "Friends anywhere type this code to join, on mobile data or any internet."
                                    : "Friends on the same Wi-Fi or hotspot type this code to join.").font(Theme.body(12)).foregroundStyle(Theme.text2)
                    Spacer()
                    SlantButton(title: app.me?.scanned == true ? "RE-SCAN MY BODY" : "SCAN MY BODY", colors: [Color(hex: 0x2E9BFF), Color(hex: 0x1C6FD1)],
                                height: 50, font: Theme.display(18)) { app.showScan() }
                    if app.mode == "teams" {
                        GhostButton(title: "SWITCH TEAM", height: 44) { app.switchTeam() }
                    }
                    if app.isHost {
                        SlantButton(title: app.startProblem ?? "START MATCH", height: 56,
                                    font: app.startProblem == nil ? Theme.display(22) : Theme.label(13, .heavy),
                                    enabled: app.startProblem == nil) { app.startMatchAsHost() }
                    } else {
                        Text("Waiting for the host to start…").font(Theme.label(13, .heavy)).foregroundStyle(Theme.text2).frame(minHeight: 44)
                    }
                }
                .frame(width: 320)
                VStack(alignment: .leading, spacing: 8) {
                    Text("PLAYERS \(app.players.count)/\(Rules.maxPlayers)").font(Theme.label(13, .black)).foregroundStyle(.white)
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(app.players) { p in playerRow(p) }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    private func playerRow(_ p: PlayerInfo) -> some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4).fill(Color(hex: Palette.of(p))).frame(width: 8, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name + (p.id == app.myId ? " (you)" : "") + (p.id == app.hostId ? " · HOST" : "") + (p.online ? "" : " · RECONNECTING")).font(Theme.label(15, .heavy)).foregroundStyle(.white)
                Text(p.team >= 0 ? "TEAM \(Palette.teamNames[p.team])" : Palette.colorNames[p.color % 8].uppercased())
                    .font(Theme.label(10, .heavy)).foregroundStyle(Color(hex: Palette.of(p)))
            }
            Spacer()
            Label(p.scanned ? "SCANNED" : "NEEDS SCAN", systemImage: p.scanned ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(Theme.label(11, .heavy)).foregroundStyle(p.scanned ? Theme.accent : Color(hex: 0xFFB020))
        }
        .padding(.horizontal, 14).frame(height: 54)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.35)))
    }
}

// MARK: - Results

struct ResultsView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        let sorted = app.players.sorted { $0.kills != $1.kills ? $0.kills > $1.kills : $0.deaths < $1.deaths }
        ZStack {
            GameBackground()
            HStack(spacing: 30) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("MATCH OVER").font(Theme.display(38)).foregroundStyle(.white)
                    if app.mode == "teams" {
                        let r = app.round.s0, b = app.round.s1
                        let win = r > b ? 0 : (b > r ? 1 : -1)
                        Text(win < 0 ? "DRAW  \(r) : \(b)" : "TEAM \(Palette.teamNames[win]) WINS  \(r) : \(b)")
                            .font(Theme.display(22)).foregroundStyle(win < 0 ? .white : Color(hex: Palette.teamColors[win]))
                    }
                    Spacer()
                    if app.isHost {
                        SlantButton(title: "BACK TO LOBBY", height: 54, font: Theme.display(20)) { app.backToLobbyAsHost() }
                    } else {
                        Text("Waiting for the host…").font(Theme.label(13, .heavy)).foregroundStyle(Theme.text2)
                    }
                    GhostButton(title: "LEAVE ROOM") { app.leaveRoom() }
                }
                .frame(width: 320)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(sorted.enumerated()), id: \.element.id) { i, p in
                        HStack {
                            Text("\(i + 1)").font(Theme.display(20)).foregroundStyle(i == 0 ? Theme.gold : .white).frame(width: 34)
                            Text(p.name + (p.id == app.myId ? " (you)" : "")).font(Theme.label(16, .heavy)).foregroundStyle(Color(hex: Palette.of(p)))
                            Spacer()
                            Text("\(p.kills) K · \(p.deaths) D").font(Theme.label(15, .heavy)).foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14).frame(height: 46)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
                    }
                    Spacer()
                }
            }
            .padding(24)
        }
    }
}

struct SoloResultsView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        ZStack {
            GameBackground()
            VStack(spacing: 14) {
                Text("YOU WERE TAKEN DOWN").font(Theme.display(34)).foregroundStyle(.white)
                Text("WAVE \(app.soloWave)   ·   SCORE \(app.soloScore)").font(Theme.display(22)).foregroundStyle(Theme.gold)
                Text(app.soloNewBest ? "New best wave!" : "Best wave: \(app.bestWave)").font(Theme.label(14, .heavy)).foregroundStyle(Theme.text2)
                HStack(spacing: 16) {
                    GhostButton(title: "HOME", height: 54) { app.quitMatch() }.frame(width: 160)
                    SlantButton(title: "PLAY AGAIN", height: 58, font: Theme.display(22)) { app.startSolo() }.frame(width: 280)
                }
                .padding(.top, 10)
            }
        }
    }
}
