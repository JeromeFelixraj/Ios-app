import Foundation

/// The room's rules, with no sockets in it, so it can be unit tested. It is a line-for-line port of the
/// Android GameServer's behaviour: the host phone is the single source of truth for health, kills and the clock.
public final class RoomLogic {
    public enum Out {
        case to(Int, JSON)
        case all(JSON)
    }

    public let mode: String           // "ffa" or "teams"
    private let clock: () -> Int64
    public private(set) var players: [PlayerInfo] = []   // join order
    private var profiles: [Int: JSON] = [:]
    private var nextId = 1
    public private(set) var phase = "lobby"
    private var matchEndsAt: Int64 = 0
    public private(set) var round = 0
    public private(set) var score = [0, 0]
    private var intermissionUntil: Int64 = 0
    private var lastWinner = -2
    private var tokens: [Int: String] = [:]
    /// How long a lost phone's seat is kept for it to reconnect.
    public static let seatHoldMs: Int64 = 45_000

    public init(mode: String, clock: @escaping () -> Int64 = nowMs) {
        self.mode = mode
        self.clock = clock
    }

    private func idx(_ id: Int) -> Int? { players.firstIndex { $0.id == id } }

    /// A phone said hello. Returns its new player id, or a reason to turn it away.
    public func hello(name raw: String) -> (id: Int?, reject: String?, out: [Out]) {
        if players.count >= Rules.maxPlayers { return (nil, "The room is full (8 players).", []) }
        if phase != "lobby" { return (nil, "A match is already running. Join after it ends.", []) }
        let id = nextId; nextId += 1
        let used = Set(players.map { $0.color })
        let color = (0..<Rules.maxPlayers).first { !used.contains($0) } ?? 0
        var team = -1
        if mode == "teams" {
            team = players.filter { $0.team == 0 }.count <= players.filter { $0.team == 1 }.count ? 0 : 1
        }
        let trimmed = String(raw.prefix(16)).trimmingCharacters(in: .whitespaces)
        players.append(PlayerInfo(id: id, name: trimmed.isEmpty ? "Player \(id)" : trimmed, team: team, color: color))
        let token = Self.makeToken()
        tokens[id] = token
        var out: [Out] = [.to(id, ["t": "welcome", "id": id, "host": id == 1, "token": token])]
        for p in players { if let prof = profiles[p.id] { out.append(.to(id, ["t": "sig", "id": p.id, "prof": prof])) } }
        out.append(.all(state()))
        return (id, nil, out)
    }

    /// A phone that lost its link came back with its id and secret token.
    public func rejoin(id: Int, token: String) -> (ok: Bool, reject: String?, out: [Out]) {
        guard let i = idx(id), let t = tokens[id], !token.isEmpty, t == token else {
            return (false, "Your seat in this room is gone. Join again with the code.", [])
        }
        players[i].online = true
        players[i].seatHeldUntil = 0
        var out: [Out] = [.to(id, ["t": "welcome", "id": id, "host": id == 1, "token": t, "rejoined": true])]
        for p in players { if let prof = profiles[p.id] { out.append(.to(id, ["t": "sig", "id": p.id, "prof": prof])) } }
        out.append(.all(state()))
        if phase == "match" { out.append(.to(id, ["t": "start"])) }
        return (true, nil, out)
    }

    /// The link to a phone died without a goodbye: hold its seat for a while.
    public func disconnect(_ id: Int) -> [Out] {
        guard let i = idx(id) else { return [] }
        players[i].online = false
        players[i].seatHeldUntil = clock() + Self.seatHoldMs
        return [.all(state())]
    }

    static func makeToken() -> String {
        let a = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String((0..<20).map { _ in a[Int.random(in: 0..<a.count)] })
    }

    public func message(_ m: JSON, from id: Int) -> [Out] {
        switch m.str("t") {
        case "ping": return [.to(id, ["t": "pong"])]
        case "sig":
            guard let prof = m.obj("prof"), let i = idx(id) else { return [] }
            profiles[id] = prof
            players[i].scanned = true
            return [.all(["t": "sig", "id": id, "prof": prof]), .all(state())]
        case "revive": return revive(id, m.int("target"))
        case "team":
            if mode == "teams", phase == "lobby", let i = idx(id) { players[i].team = 1 - players[i].team }
            return [.all(state())]
        case "start": return id == 1 ? startMatch() : []
        case "lobby":
            guard id == 1 else { return [] }
            phase = "lobby"
            return [.all(state())]
        case "shot": return shot(id, m.int("target"), m.int("dmg", Rules.shotDamage))
        case "heal":
            if let i = idx(id), players[i].alive, phase == "match" {
                players[i].hp = min(Rules.maxHP, players[i].hp + max(0, min(50, m.int("amt"))))
            }
            return [.all(state())]
        default: return []
        }
    }

    public func drop(_ id: Int) -> [Out] {
        guard let i = idx(id) else { return [] }
        players.remove(at: i)
        profiles[id] = nil
        tokens[id] = nil
        return [.all(["t": "left", "id": id]), .all(state())]
    }

    private func startMatch() -> [Out] {
        phase = "match"
        for i in players.indices { players[i].kills = 0; players[i].deaths = 0 }
        score = [0, 0]; round = 0; lastWinner = -2
        startRound()
        return [.all(["t": "start"]), .all(state())]
    }

    private func startRound() {
        round += 1
        intermissionUntil = 0
        matchEndsAt = clock() + (mode == "teams" ? Rules.roundMs : Rules.matchMs)
        for i in players.indices { players[i].hp = Rules.maxHP; players[i].alive = true; players[i].downed = false }
    }

    private func revive(_ id: Int, _ target: Int) -> [Out] {
        guard let r = idx(id), let t = idx(target), phase == "match", intermissionUntil == 0,
              players[r].alive, players[t].downed, players[r].team == players[t].team else { return [] }
        players[t].downed = false; players[t].alive = true; players[t].hp = 40
        return [.all(["t": "revived", "by": id, "target": target]), .all(state())]
    }

    /// Clash rounds: a team wins the round when the other has nobody standing, or on time by players then health.
    @discardableResult
    private func checkRound(_ now: Int64) -> Bool {
        guard mode == "teams", phase == "match", intermissionUntil == 0 else { return false }
        let up0 = players.filter { $0.team == 0 && $0.alive }
        let up1 = players.filter { $0.team == 1 && $0.alive }
        var winner = -2
        if up0.isEmpty || up1.isEmpty {
            winner = !up0.isEmpty ? 0 : (!up1.isEmpty ? 1 : -1)
        } else if now >= matchEndsAt {
            let hp0 = up0.reduce(0) { $0 + $1.hp }, hp1 = up1.reduce(0) { $0 + $1.hp }
            if up0.count != up1.count { winner = up0.count > up1.count ? 0 : 1 }
            else if hp0 != hp1 { winner = hp0 > hp1 ? 0 : 1 }
            else { winner = -1 }
        }
        if winner == -2 { return false }
        if winner >= 0 { score[winner] += 1 }
        lastWinner = winner
        if score[0] >= Rules.roundsToWin || score[1] >= Rules.roundsToWin { phase = "over" }
        else { intermissionUntil = now + Rules.intermissionMs }
        return true
    }

    private func shot(_ shooter: Int, _ target: Int, _ dmgIn: Int) -> [Out] {
        let dmg = max(1, min(Rules.maxHP, dmgIn))
        guard phase == "match", shooter != target, intermissionUntil == 0,
              let s = idx(shooter), let t = idx(target), players[s].alive else { return [] }
        if mode == "teams" && players[s].team == players[t].team { return [] }
        let now = clock()
        var killed = false
        var hpLeft = 0
        if players[t].downed {           // finish a downed enemy
            players[t].downed = false; killed = true
        } else {
            guard players[t].alive else { return [] }
            players[t].hp = max(0, players[t].hp - dmg)
            hpLeft = players[t].hp
            if players[t].hp == 0 {
                players[t].alive = false; players[t].deaths += 1; players[s].kills += 1
                if mode == "teams" { players[t].downed = true; players[t].bleedAt = now + Rules.bleedMs }
                else { players[t].respawnAt = now + Rules.respawnMs }
                killed = true
            }
        }
        checkRound(now)
        return [.all(["t": "hit", "by": shooter, "target": target, "hp": hpLeft, "kill": killed, "dmg": dmg]), .all(state())]
    }

    /// Called four times a second by the host.
    public func tick() -> [Out] {
        let now = clock()
        var freed: [Out] = []
        for p in players where !p.online && p.seatHeldUntil > 0 && now >= p.seatHeldUntil { freed += drop(p.id) }
        guard phase == "match" else { return freed }
        if mode == "teams" {
            for i in players.indices where players[i].downed && now >= players[i].bleedAt { players[i].downed = false }
            if intermissionUntil > 0 && now >= intermissionUntil { startRound() }
            checkRound(now)
        } else {
            for i in players.indices where !players[i].alive && now >= players[i].respawnAt {
                players[i].alive = true; players[i].hp = Rules.maxHP
            }
            if now >= matchEndsAt { phase = "over" }
        }
        return freed + [.all(state())]
    }

    public func state() -> JSON {
        let now = clock()
        return [
            "t": "state", "phase": phase, "mode": mode, "host": 1,
            "timeLeft": phase == "match" ? max(0, matchEndsAt - now) : 0,
            "round": round, "s0": score[0], "s1": score[1], "lastWinner": lastWinner,
            "intermission": intermissionUntil > 0 ? max(0, intermissionUntil - now) : 0,
            "players": players.map { $0.toJSON(now: now) },
        ]
    }
}
