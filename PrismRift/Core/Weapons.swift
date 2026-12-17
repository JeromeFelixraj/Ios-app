import Foundation

public enum SoundKind: String, CaseIterable { case pistol = "PISTOL", smg = "SMG", rifle = "RIFLE", sniper = "SNIPER", shotgun = "SHOTGUN", lmg = "LMG" }

/// Weapon tuning, same numbers as the Android Arsenal (damage values must match so mixed rooms are fair).
/// Spread is a fraction of the camera image height.
public struct Weapon: Identifiable {
    public let id: Int
    public let name: String
    public let type: String
    public let model: String      // GLB file name in Resources/Models
    public let damage: Int
    public let pellets: Int
    public let rpm: Int
    public let auto: Bool
    public let magSize: Int
    public let reserveStart: Int
    public let reloadMs: Int
    public let spreadHip: Float
    public let spreadAds: Float
    public let recoilPitch: Float  // degrees of kick per shot
    public let recoilBack: Float   // metres back per shot
    public let scope: Bool
    public let sound: SoundKind
    /// Gun position from the camera, in metres (x right, y up, -z forward). The barrel always points
    /// straight down -z with no cant, so the bullet line runs straight into the crosshair.
    public let hip: SIMD3<Float>
    public let ads: SIMD3<Float>
    public let muzzle: SIMD3<Float>  // muzzle tip in gun space
    public var shotInterval: Double { 60.0 / Double(rpm) }
}

public enum Arsenal {
    public static let all: [Weapon] = [
        Weapon(id: 0, name: "KESTREL P9", type: "Pistol", model: "pistol", damage: 25, pellets: 1, rpm: 320, auto: false,
               magSize: 15, reserveStart: 60, reloadMs: 1400, spreadHip: 0.030, spreadAds: 0.006, recoilPitch: 7, recoilBack: 0.020,
               scope: false, sound: .pistol, hip: [0.07, -0.10, -0.30], ads: [0, -0.0445, -0.26], muzzle: [0, 0.025, -0.196]),
        Weapon(id: 1, name: "HORNET SMG", type: "SMG", model: "smg", damage: 14, pellets: 1, rpm: 850, auto: true,
               magSize: 30, reserveStart: 120, reloadMs: 1800, spreadHip: 0.050, spreadAds: 0.014, recoilPitch: 2.4, recoilBack: 0.010,
               scope: false, sound: .smg, hip: [0.08, -0.12, -0.28], ads: [0, -0.0775, -0.215], muzzle: [0, 0.020, -0.431]),
        Weapon(id: 2, name: "RANGER AR-7", type: "Assault rifle", model: "rifle", damage: 22, pellets: 1, rpm: 620, auto: true,
               magSize: 30, reserveStart: 90, reloadMs: 2200, spreadHip: 0.040, spreadAds: 0.006, recoilPitch: 3.2, recoilBack: 0.014,
               scope: false, sound: .rifle, hip: [0.08, -0.13, -0.27], ads: [0, -0.0810, -0.195], muzzle: [0, 0.022, -0.769]),
        Weapon(id: 3, name: "TALON .338", type: "Sniper", model: "sniper", damage: 100, pellets: 1, rpm: 45, auto: false,
               magSize: 5, reserveStart: 20, reloadMs: 2800, spreadHip: 0.120, spreadAds: 0.0, recoilPitch: 12, recoilBack: 0.045,
               scope: true, sound: .sniper, hip: [0.08, -0.14, -0.25], ads: [0, -0.088, -0.16], muzzle: [0, 0.032, -0.979]),
        Weapon(id: 4, name: "BREAKER 12", type: "Shotgun", model: "shotgun", damage: 12, pellets: 8, rpm: 70, auto: false,
               magSize: 6, reserveStart: 30, reloadMs: 2600, spreadHip: 0.085, spreadAds: 0.060, recoilPitch: 10, recoilBack: 0.040,
               scope: false, sound: .shotgun, hip: [0.08, -0.13, -0.27], ads: [0, -0.0475, -0.20], muzzle: [0, 0.031, -0.716]),
        Weapon(id: 5, name: "BULLDOG M60", type: "LMG", model: "lmg", damage: 20, pellets: 1, rpm: 700, auto: true,
               magSize: 100, reserveStart: 200, reloadMs: 4000, spreadHip: 0.060, spreadAds: 0.020, recoilPitch: 3.0, recoilBack: 0.016,
               scope: false, sound: .lmg, hip: [0.09, -0.14, -0.28], ads: [0, -0.1000, -0.215], muzzle: [0, 0.022, -0.841]),
    ]
}

public struct ReloadCue {
    public enum Kind { case magOut, magIn, rack, shell }
    public let at: Double   // 0..1 of the reload time
    public let kind: Kind
}

public extension Weapon {
    /// The beats of each gun's reload, each with its own sound and haptic tick.
    var reloadCues: [ReloadCue] {
        switch sound {
        case .shotgun: return (0..<4).map { ReloadCue(at: 0.20 + Double($0) * 0.15, kind: .shell) } + [ReloadCue(at: 0.86, kind: .rack)]
        case .pistol: return [ReloadCue(at: 0.18, kind: .magOut), ReloadCue(at: 0.52, kind: .magIn), ReloadCue(at: 0.80, kind: .rack)]
        case .sniper: return [ReloadCue(at: 0.18, kind: .magOut), ReloadCue(at: 0.50, kind: .magIn), ReloadCue(at: 0.74, kind: .rack), ReloadCue(at: 0.86, kind: .rack)]
        default: return [ReloadCue(at: 0.20, kind: .magOut), ReloadCue(at: 0.56, kind: .magIn), ReloadCue(at: 0.82, kind: .rack)]
        }
    }

    /// 0..1 stats for the armory bars.
    var statDamage: Float { min(1, Float(damage * pellets) / 100) }
    var statRate: Float { min(1, Float(rpm) / 900) }
    var statRange: Float { 1 - min(1, spreadHip / 0.12) * 0.8 }
    var statMag: Float { min(1, Float(magSize) / 100) }
}
