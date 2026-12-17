import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Room codes encode the host's local IPv4 address, exactly like Android's RoomCode, so a code
/// made on an iPhone can be typed on an Android phone and the other way round.
public enum RoomCode {
    public static let onlineLength = 5
    public static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ") // no 0/O/1/I/L

    public static func encode(_ ip: String) -> String? {
        let parts = ip.split(separator: ".").compactMap { UInt64($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
        var n = (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
        var s: [Character] = []
        let base = UInt64(alphabet.count)
        while n > 0 { s.append(alphabet[Int(n % base)]); n /= base }
        while s.count < 7 { s.append(alphabet[0]) }
        return String(s.reversed())
    }

    public static func decode(_ code: String) -> String? {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        if clean.contains(".") { return clean } // a raw IP typed by hand
        var n: UInt64 = 0
        for c in clean {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            n = n * UInt64(alphabet.count) + UInt64(v)
            if n > 0xFFFF_FFFF { return nil }
        }
        guard n > 0 else { return nil }
        return "\((n >> 24) & 255).\((n >> 16) & 255).\((n >> 8) & 255).\(n & 255)"
    }

    /// The phone's private IPv4 address on Wi-Fi (en0) or its own hotspot (bridge100).
    public static func localIP() -> String? {
        var candidates: [(String, String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let flags = Int(p.pointee.ifa_flags)
            guard let sa = p.pointee.ifa_addr, Int32(sa.pointee.sa_family) == Int32(AF_INET),
                  flags & Int(IFF_UP) != 0, flags & Int(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            #if canImport(Darwin)
            let len = socklen_t(sa.pointee.sa_len)
            #else
            let len = socklen_t(MemoryLayout<sockaddr_in>.size)
            #endif
            guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard isPrivate(ip) else { continue }
            candidates.append((String(cString: p.pointee.ifa_name), ip))
        }
        let preferred = candidates.first { $0.0 == "en0" } ?? candidates.first { $0.0.hasPrefix("bridge") }
            ?? candidates.first { $0.0.hasPrefix("en") }
        return (preferred ?? candidates.first)?.1
    }

    public static func isPrivate(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }
}
