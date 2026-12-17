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
    @Published var hostId = 1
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
    /// True for a large-area room on the online server.
    @Published var online = false
    /// The link dropped and we're trying to get our seat back.
    @Published var reconnecting = false
    /// Online server as "host" or "host:port". Empty until the server is set up.
    @Published var onlineServer: String { didSet { UserDefaults.standard.set(onlineServer, forKey: "onlineServer") } }
    /// The game's own Cloudflare server for large-area rooms. Can be changed in Settings.
    static let defaultServer = "https://prism-rift-rooms.gamear.workers.dev"
    private var token = ""
    private var linkHost = ""
    /// Online server address without the room path, for rejoining.
    private var linkBase = ""
    private var linkPort = Rules.port
    private var reconnectUntil = Date.distantPast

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
        onlineServer = d.string(forKey: "onlineServer") ?? ""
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

    func createRoom(_ mode: String, online: Bool = false) {
        guard let n = cleanName() else { return }
        if online { createOnlineRoom(mode, name: n); return }
        guard let ip = RoomCode.localIP(), let code = RoomCode.encode(ip) else {
            showToast("Join a Wi-Fi network or turn on your hotspot first"); return
        }
        leaveRoom(silent: true)
        let s = GameServer(mode: mode)
        s.start { [weak self] msg in self?.showToast(msg); self?.leaveRoom(silent: true) }
        server = s
        roomCode = code
        isHost = true
        self.online = false
        self.mode = mode
        // give the listener a moment, then join our own room like everyone else
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.connect(host: "127.0.0.1", port: Rules.port, first: ["t": "hello", "name": n])
        }
    }

    /// Large-area room through the online relay server.
    func createOnlineRoom(_ mode: String, name: String) {
        guard let (host, port) = parsedServer() else {
            showToast("Set the online server address in Settings first"); return
        }
        leaveRoom(silent: true)
        roomCode = ""
        isHost = true
        online = true
        self.mode = mode
        connect(host: Self.route(host, "/create"), port: port, first: ["t": "create", "mode": mode, "name": name])
    }

    /// "host" or "host:port" from settings.
    func parsedServer() -> (String, UInt16)? {
        var raw = onlineServer.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { raw = Self.defaultServer }
        // online server on a WebSocket, e.g. wss://prismrift.example.workers.dev (https maps to wss)
        var base = raw
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasPrefix("https://") { return ("wss://" + base.dropFirst(8), 0) }
        if base.hasPrefix("http://") { return ("ws://" + base.dropFirst(7), 0) }
        if base.contains("://") { return (base, 0) }
        if base.hasSuffix(".workers.dev") { return ("wss://" + base, 0) }
        if let colon = raw.lastIndex(of: ":"), !raw.hasPrefix("["), let p = UInt16(raw[raw.index(after: colon)...]) {
            return (String(raw[..<colon]), p)
        }
        return (raw, Rules.port)
    }

    /// The Cloudflare server picks the room from the URL path; a plain TCP server ignores it.
    static func route(_ host: String, _ path: String) -> String {
        host.contains("://") ? host + path : host
    }

    func joinRoom(code raw: String) {
        guard let n = cleanName() else { return }
        let code = raw.trimmingCharacters(in: .whitespaces).uppercased()
        if code.count == RoomCode.onlineLength {
            guard code.allSatisfy({ RoomCode.alphabet.contains($0) }) else { showToast("That room code doesn't look right"); return }
            guard let (host, port) = parsedServer() else { showToast("Set the online server address in Settings first"); return }
            leaveRoom(silent: true)
            roomCode = code; isHost = false; online = true
            connect(host: Self.route(host, "/room/" + code), port: port, first: ["t": "join", "code": code, "name": n])
            return
        }
        guard let ip = RoomCode.decode(code) else { showToast("That room code doesn't look right"); return }
        leaveRoom(silent: true)
        roomCode = code
        isHost = false
        online = false
        connect(host: ip, port: Rules.port, first: ["t": "hello", "name": n])
    }

    private var failMessage: String {
        online ? "Couldn't reach the online server. Check your mobile data and the server address."
               : "Couldn't reach the room. Check the code and that you're on the same Wi-Fi or hotspot."
    }

    private func connect(host: String, port: UInt16, first: JSON) {
        linkHost = host; linkPort = port
        if online, let (base, _) = parsedServer() { linkBase = base }
        let c = GameClient()
        c.onMessage = { [weak self] m in self?.handle(m) }
        c.onDisconnected = { [weak self, weak c] in
            guard let self, let c, self.client === c else { return }
            self.beginReconnect()
        }
        client = c
        c.connect(host: host, port: port, first: first, failMsg: failMessage) { [weak self, weak c] msg in
            guard let self, let c, self.client === c else { return }
            self.showToast(msg)
            self.leaveRoom(silent: true)
        }
    }

    // MARK: reconnect: every 1.2 s for up to 40 s, asking for our old seat with the secret token

    private func beginReconnect() {
        guard myId > 0, !token.isEmpty else {
            showToast("Disconnected from the room"); leaveRoom(silent: true); return
        }
        if !reconnecting {
            reconnecting = true
            reconnectUntil = Date().addingTimeInterval(40)
        }
        attemptRejoin()
    }

    private func attemptRejoin() {
        guard reconnecting else { return }
        if Date() > reconnectUntil {
            reconnecting = false
            showToast("Lost the room. Join again with the code.")
            leaveRoom(silent: true)
            return
        }
        var first: JSON = ["t": "rejoin", "id": myId, "token": token]
        if online { first["code"] = roomCode }
        let c = GameClient()
        c.onMessage = { [weak self] m in self?.handle(m) }
        c.onDisconnected = { [weak self, weak c] in
            guard let self, let c, self.client === c else { return }
            self.beginReconnect()
        }
        client = c
        let target = online ? Self.route(linkBase, "/room/" + roomCode) : linkHost
        c.connect(host: target, port: linkPort, first: first, failMsg: "") { [weak self, weak c] _ in
            guard let self, let c, self.client === c else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.attemptRejoin() }
        }
    }

    func leaveRoom(silent: Bool = false) {
        reconnecting = false
        token = ""
        client?.close(leave: true); client = nil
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
        case "room":
            roomCode = m.str("code").uppercased()
        case "welcome":
            myId = m.int("id")
            isHost = m.bool("host")
            let t = m.str("token")
            if !t.isEmpty { token = t }
            if let p = myProfile { send(["t": "sig", "prof": p.toJSON()]) }
            if m.bool("rejoined") {
                reconnecting = false
                feel.uiTick()
            } else {
                reset([.home, .lobby])
            }
        case "reject":
            showToast(m.str("reason", "The room turned you away"))
            leaveRoom(silent: true)
        case "state": onState(m)
        case "sig":
            if let p = m.obj("prof") { profiles[m.int("id")] = Profile.from(p); match?.profilesChanged() }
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
        if m["host"] != nil { hostId = m.int("host", 1); isHost = hostId == myId }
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
