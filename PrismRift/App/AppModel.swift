import SwiftUI

enum Screen: Equatable { case home, armory, howTo, lobby, scan, match, results, soloResults }

enum GameMode: String, CaseIterable {
    case solo, ffa, teams
    var title: String { self == .solo ? "SOLO" : (self == .ffa ? "FREE FOR ALL" : "CLASH SQUAD") }
    var blurb: String {
        switch self {
        case .solo: return "Drones hunt you around the room. Find them, dodge their bolts, shoot them down."
        case .ffa: return "Every player for themselves, each in their own colour. 5 minutes, respawn in 8 s."
        case .teams: return "RED vs BLUE rounds. No respawn, revive your squad. First to 5 wins."
        }
    }
    var colors: [Color] {
        switch self {
        case .solo: return [Color(hex: 0xFF9A1F), Color(hex: 0xE2483D)]
        case .ffa: return [Color(hex: 0xFF3B7A), Color(hex: 0x8E2BFF)]
        case .teams: return [Color(hex: 0x2E9BFF), Color(hex: 0xFF3B5C)]
        }
    }
}

/// App state: navigation, settings, and the room connection. The AR match itself lives in MatchController.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var stack: [Screen] = [.home]
    var screen: Screen { stack.last ?? .home }

    // settings, kept between launches
    @Published var name: String { didSet { UserDefaults.standard.set(name, forKey: "name") } }
    @Published var weaponIdx: Int { didSet { UserDefaults.standard.set(weaponIdx, forKey: "weapon") } }
    @Published var feelPreset: Int { didSet { UserDefaults.standard.set(feelPreset, forKey: "feel"); feel.preset = feelPreset } }
    @Published var selectedMode: GameMode { didSet { UserDefaults.standard.set(selectedMode.rawValue, forKey: "mode") } }
    @Published var bestWave: Int { didSet { UserDefaults.standard.set(bestWave, forKey: "bestWave") } }
    @Published var toast: String?

    // room
    @Published var roomCode = ""
    @Published var isHost = false
    @Published var myId = -1
    @Published var mode = "ffa"
    @Published var phase = "lobby"
    @Published var timeLeft: Int64 = 0
    @Published var players: [PlayerInfo] = []
    @Published var round = RoundInfo()
    var profiles: [Int: Profile] = [:]
    var myProfile: Profile?
    private var server: GameServer?
    private var client: GameClient?

    // solo results
    @Published var soloWave = 0
    @Published var soloScore = 0
    @Published var soloNewBest = false

    let sfx = Sfx()
    let feel = Feel()
    private(set) var match: MatchController?

    init() {
        let d = UserDefaults.standard
        name = d.string(forKey: "name") ?? ""
        weaponIdx = min(Arsenal.all.count - 1, d.object(forKey: "weapon") as? Int ?? 2)
        feelPreset = d.integer(forKey: "feel")
        selectedMode = GameMode(rawValue: d.string(forKey: "mode") ?? "") ?? .solo
        bestWave = d.integer(forKey: "bestWave")
        feel.preset = feelPreset
    }

    var me: PlayerInfo? { players.first { $0.id == myId } }
    var weapon: Weapon { Arsenal.all[weaponIdx] }

    // MARK: navigation (a stack: push overlays, pop for back)

    func push(_ s: Screen) { stack.append(s); sfx.play("ui") }
    func pop() {
        if stack.count > 1 { stack.removeLast() }
        sfx.play("ui")
    }
    private func reset(_ s: [Screen]) { stack = s }

    func showToast(_ s: String) {
        toast = s
        let mine = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in if self?.toast == mine { self?.toast = nil } }
    }

    private func cleanName() -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { showToast("Type your name first"); return nil }
        name = String(n.prefix(16))
        return name
    }

    // MARK: rooms

    func play() {
        switch selectedMode {
        case .solo: startSolo()
        case .ffa: createRoom("ffa")
        case .teams: createRoom("teams")
        }
    }

    func createRoom(_ mode: String) {
        guard let n = cleanName() else { return }
        guard let ip = RoomCode.localIP(), let code = RoomCode.encode(ip) else {
            showToast("Join a Wi-Fi network or turn on your hotspot first"); return
        }
        leaveRoom(silent: true)
        let s = GameServer(mode: mode)
        s.start { [weak self] msg in self?.showToast(msg); self?.leaveRoom(silent: true) }
        server = s
        roomCode = code
        isHost = true
        self.mode = mode
        // give the listener a moment, then join our own room like everyone else
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.connect("127.0.0.1", n) }
    }

    func joinRoom(code: String) {
        guard let n = cleanName() else { return }
        guard let ip = RoomCode.decode(code) else { showToast("That room code doesn't look right"); return }
        leaveRoom(silent: true)
        roomCode = code.uppercased()
        isHost = false
        connect(ip, n)
    }

    private func connect(_ ip: String, _ name: String) {
        let c = GameClient()
        c.onMessage = { [weak self] m in self?.handle(m) }
        c.onDisconnected = { [weak self] in
            self?.showToast("Disconnected from the room")
            self?.leaveRoom(silent: true)
        }
        client = c
        c.connect(ip: ip, name: name) { [weak self] msg in
            self?.showToast(msg)
            self?.leaveRoom(silent: true)
        }
    }

    func leaveRoom(silent: Bool = false) {
        client?.close(); client = nil
        server?.stop(); server = nil
        match?.stop(); match = nil
        players = []; profiles = [:]; myId = -1; phase = "lobby"; isHost = false
        if !silent || screen != .home { reset([.home]) }
    }

    func send(_ o: JSON) { client?.send(o) }

    func startMatchAsHost() { send(["t": "start"]) }
    func switchTeam() { send(["t": "team"]) }
    func backToLobbyAsHost() { send(["t": "lobby"]) }

    var startProblem: String? {
        if players.count < 2 { return "Waiting for players to join" }
        if !players.allSatisfy({ $0.scanned }) { return "Everyone needs to scan first" }
        if mode == "teams" && (!players.contains { $0.team == 0 } || !players.contains { $0.team == 1 }) { return "Both teams need a player" }
        return nil
    }

    // MARK: body scan

    func showScan() {
        match?.stop()
        let m = MatchController(app: self, kind: .scan)
        match = m
        push(.scan)
    }

    func finishScan(_ profile: Profile) {
        myProfile = profile
        send(["t": "sig", "prof": profile.toJSON()])
        sfx.play("pickup"); feel.pickup()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.screen == .scan else { return }
            self.match?.stop(); self.match = nil
            self.pop()
        }
    }

    func cancelScan() {
        match?.stop(); match = nil
        pop()
    }

    // MARK: matches

    func startSolo() {
        leaveRoom(silent: true)
        mode = "solo"; phase = "match"; myId = 0
        var me = PlayerInfo(id: 0, name: name.isEmpty ? "You" : name)
        me.scanned = true
        players = [me]
        enterMatch()
    }

    private func enterMatch() {
        match?.stop()
        match = MatchController(app: self, kind: mode == "solo" ? .solo : .multiplayer)
        reset([.home, .match])
    }

    func soloOver(wave: Int, score: Int) {
        soloWave = wave; soloScore = score
        soloNewBest = wave > bestWave
        if soloNewBest { bestWave = wave }
        match?.stop(); match = nil
        reset([.home, .soloResults])
    }

    func quitMatch() {
        if mode == "solo" { match?.stop(); match = nil; mode = "ffa"; players = []; reset([.home]) }
        else { leaveRoom() }
    }

    /// Solo player health changes come from the drones, not from a server.
    func setSoloHP(_ hp: Int) {
        guard mode == "solo", !players.isEmpty else { return }
        players[0].hp = max(0, min(Rules.maxHP, hp))
        players[0].alive = players[0].hp > 0
    }

    // MARK: network events

    private func handle(_ m: JSON) {
        switch m.str("t") {
        case "welcome":
            myId = m.int("id")
            if let p = myProfile { send(["t": "sig", "prof": p.toJSON()]) }
            reset([.home, .lobby])
        case "reject":
            showToast(m.str("reason", "The room turned you away"))
            leaveRoom(silent: true)
        case "state": onState(m)
        case "sig":
            if let p = m.obj("prof") { profiles[m.int("id")] = Profile.from(p) }
        case "revived": match?.onRevived(by: m.int("by"), target: m.int("target"))
        case "hit": match?.onHit(by: m.int("by"), target: m.int("target"), hp: m.int("hp"), kill: m.bool("kill"), dmg: m.int("dmg", Rules.shotDamage))
        case "start": if screen != .match { enterMatch() }
        case "left": profiles[m.int("id")] = nil
        default: break
        }
    }

    private func onState(_ m: JSON) {
        guard mode != "solo" || client != nil else { return }
        let now = nowMs()
        let prevRound = round
        round = RoundInfo(round: m.int("round"), s0: m.int("s0"), s1: m.int("s1"),
                          intermissionMs: m.int64("intermission"), lastWinner: m.int("lastWinner", -2))
        phase = m.str("phase", "lobby")
        mode = m.str("mode", "ffa")
        timeLeft = m.int64("timeLeft")
        players = m.arr("players").compactMap { ($0 as? JSON).map { PlayerInfo.from($0, now: now) } }
        let present = Set(players.map { $0.id })
        profiles = profiles.filter { present.contains($0.key) }
        if screen == .match { match?.onRoundState(prev: prevRound, now: round) }
        switch phase {
        case "match" where screen != .match && screen != .scan: enterMatch()
        case "over" where screen != .results:
            match?.stop(); match = nil
            reset([.home, .results])
        case "lobby" where screen == .results || screen == .match:
            match?.stop(); match = nil
            reset([.home, .lobby])
        default: break
        }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: alpha)
    }
}
