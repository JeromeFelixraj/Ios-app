import Foundation

// Wire protocol shared with the Android build (Net.kt). Do not rename fields:
// iPhones and Android phones join the same rooms over TCP 47777, one JSON object per line.

public enum Rules {
    public static let port: UInt16 = 47777
    public static let maxPlayers = 8
    public static let maxHP = 100
    public static let shotDamage = 20
    public static let respawnMs: Int64 = 8_000
    public static let matchMs: Int64 = 5 * 60 * 1000
    public static let roundMs: Int64 = 2 * 60 * 1000
    public static let roundsToWin = 5
    public static let intermissionMs: Int64 = 6_000
    public static let bleedMs: Int64 = 15_000
}

public typealias JSON = [String: Any]

public enum Wire {
    /// One message, newline-terminated, as UTF-8 bytes.
    public static func encode(_ o: JSON) -> Data {
        var d = (try? JSONSerialization.data(withJSONObject: o, options: [])) ?? Data("{}".utf8)
        d.append(0x0A)
        return d
    }

    public static func decode(_ line: Data) -> JSON? {
        guard !line.isEmpty, let any = try? JSONSerialization.jsonObject(with: line, options: []) else { return nil }
        return any as? JSON
    }

    /// Splits a growing receive buffer into complete lines, leaving any partial line in the buffer.
    public static func takeLines(_ buffer: inout Data) -> [Data] {
        var out: [Data] = []
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { out.append(line) }
        }
        return out
    }
}

// MARK: - tolerant JSON readers (Android's org.json writes ints and longs as plain numbers)

public extension Dictionary where Key == String, Value == Any {
    func int(_ k: String, _ def: Int = 0) -> Int {
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String, let v = Int(s) { return v }
        return def
    }
    func int64(_ k: String, _ def: Int64 = 0) -> Int64 {
        if let n = self[k] as? NSNumber { return n.int64Value }
        return def
    }
    func bool(_ k: String, _ def: Bool = false) -> Bool {
        if let b = self[k] as? Bool { return b }
        if let n = self[k] as? NSNumber { return n.intValue != 0 }
        return def
    }
    func str(_ k: String, _ def: String = "") -> String { (self[k] as? String) ?? def }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func arr(_ k: String) -> [Any] { (self[k] as? [Any]) ?? [] }
}

public func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

public struct RoundInfo: Equatable {
    public var round = 0, s0 = 0, s1 = 0
    public var intermissionMs: Int64 = 0
    public var lastWinner = -2
    public init(round: Int = 0, s0: Int = 0, s1: Int = 0, intermissionMs: Int64 = 0, lastWinner: Int = -2) {
        self.round = round; self.s0 = s0; self.s1 = s1; self.intermissionMs = intermissionMs; self.lastWinner = lastWinner
    }
}

public struct PlayerInfo: Identifiable, Equatable {
    public let id: Int
    public var name: String
    public var hp = Rules.maxHP
    public var alive = true
    public var kills = 0
    public var deaths = 0
    public var scanned = false
    public var team = -1
    public var color = 0
    public var respawnAt: Int64 = 0
    public var downed = false
    public var bleedAt: Int64 = 0
    /// False while the phone has lost its link and the room is holding its seat.
    public var online = true
    /// When a held seat is given up, if the phone doesn't come back (host only).
    public var seatHeldUntil: Int64 = 0

    public init(id: Int, name: String, team: Int = -1, color: Int = 0) {
        self.id = id; self.name = name; self.team = team; self.color = color
    }

    public func toJSON(now: Int64) -> JSON {
        [
            "id": id, "name": name, "hp": hp, "alive": alive, "kills": kills, "deaths": deaths,
            "scanned": scanned, "team": team, "color": color, "downed": downed, "online": online,
            "bleedIn": downed ? max(0, bleedAt - now) : 0,
            "respawnIn": alive ? 0 : max(0, respawnAt - now),
        ]
    }

    public static func from(_ o: JSON, now: Int64 = nowMs()) -> PlayerInfo {
        var p = PlayerInfo(id: o.int("id"), name: o.str("name", "Player"), team: o.int("team", -1), color: o.int("color"))
        p.hp = o.int("hp", Rules.maxHP)
        p.alive = o.bool("alive", true)
        p.kills = o.int("kills"); p.deaths = o.int("deaths")
        p.scanned = o.bool("scanned")
        p.downed = o.bool("downed")
        p.online = o.bool("online", true)
        p.bleedAt = now + o.int64("bleedIn")
        p.respawnAt = now + o.int64("respawnIn")
        return p
    }
}

/// Player and team colours, same order as Android's Palette so everyone sees the same colour per player.
public enum Palette {
    public static let colors: [UInt32] = [0xFF3B5C, 0x2E9BFF, 0x7CFF4F, 0xFFB020, 0xA06BFF, 0x22E0C8, 0xFF5FD2, 0xF2F2F2]
    public static let colorNames = ["Crimson", "Azure", "Lime", "Amber", "Violet", "Teal", "Pink", "White"]
    public static let teamColors: [UInt32] = [0xFF3B5C, 0x2E9BFF]
    public static let teamNames = ["RED", "BLUE"]
    public static func of(_ p: PlayerInfo) -> UInt32 {
        p.team >= 0 ? teamColors[p.team % 2] : colors[((p.color % colors.count) + colors.count) % colors.count]
    }
}
