import Darwin
import Foundation

/// Finds a Screen Cast bridge serving the Network mod's link: a `TGD?` UDP datagram to port 47801 (the hotspot address,
/// 255.255.255.255 and each interface's directed broadcast, every 250 ms) answered by `TGD! <ipv4> <port>\n`. Only a reply
/// whose address is the one it came from counts. In join mode the goggles' Wi-Fi chip drops broadcasts while it sleeps
/// (Screen Cast's README), so after 1 s it also asks each address of this computer's networks (up to a /22 each,
/// nearest to ours first, 160 a second), like `tg screencast --discover`: a frame to the goggles' own address wakes it.
public enum CastDiscovery {
    public static let hotspot = "192.168.4.1"

    /// (address, TCP port) or nil after `timeout` seconds. Blocking.
    public static func find(port: UInt16 = 47801, timeout: Double = 12, also: [String] = [],
                            progress: (String) -> Void = { _ in }) -> (String, UInt16)? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 25_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let nets = networks()
        let targets = also + [hotspot, "255.255.255.255"] + nets.map(\.broadcast)
        let sweep = sweepOrder(nets)
        var swept = 0, sweepStarted = false
        let start = Date(), end = start.addingTimeInterval(timeout)
        var lastBroadcast = Date.distantPast
        while Date() < end {
            if Date().timeIntervalSince(lastBroadcast) >= 0.25 {
                for t in targets { sendRequest(fd, to: t, port: port) }
                lastBroadcast = Date()
            }
            if Date().timeIntervalSince(start) >= 1, swept < sweep.count {
                if !sweepStarted {
                    sweepStarted = true
                    progress("no broadcast answer, asking the \(sweep.count) addresses of \(nets.map(\.cidr).joined(separator: ", ")) one by one")
                }
                for t in sweep[swept..<min(sweep.count, swept + 4)] { sendRequest(fd, to: t, port: port) }   // 4 per 25 ms
                swept += 4
            }
            var buf = [UInt8](repeating: 0, count: 128)
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            if let hit = parse(String(decoding: buf[0..<n], as: UTF8.self), from: address(from.sin_addr)) { return hit }
        }
        return nil
    }

    struct Network { var ip: UInt32, mask: UInt32
        var broadcast: String { string(ip | ~mask) }
        var cidr: String { "\(string(ip & mask))/\(mask.nonzeroBitCount)" }
    }

    /// Each network's host addresses but ours, nearest to ours first; a network wider than a /22 is cut to the /22 around us
    static func sweepOrder(_ nets: [Network]) -> [String] {
        var out: [String] = []
        for n in nets {
            let mask = max(n.mask, 0xFFFF_FC00)
            let base = n.ip & mask, last = n.ip | ~mask
            guard last > base + 1 else { continue }
            let hosts = (base + 1..<last).filter { $0 != n.ip }
            out += hosts.sorted { (Int64($0) - Int64(n.ip)).magnitude < (Int64($1) - Int64(n.ip)).magnitude }.map(string)
        }
        return out
    }

    static func string(_ v: UInt32) -> String { "\(v >> 24).\(v >> 16 & 255).\(v >> 8 & 255).\(v & 255)" }

    /// `TGD! <ipv4> <port>`, only when the address is the sender's
    public static func parse(_ reply: String, from sender: String) -> (String, UInt16)? {
        let parts = reply.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard parts.count == 3, parts[0] == "TGD!", parts[1] == sender, let p = UInt16(parts[2]), p > 0 else { return nil }
        return (sender, p)
    }

    private static func sendRequest(_ fd: Int32, to ip: String, port: UInt16) {
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return }
        let msg = Array("TGD?".utf8)
        _ = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, msg, msg.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func address(_ a: in_addr) -> String {
        var a = a
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }

    /// Each up, broadcast-capable IPv4 interface's address and mask (not loopback)
    static func networks() -> [Network] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [Network] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard i.ifa_flags & UInt32(IFF_BROADCAST) != 0, i.ifa_flags & UInt32(IFF_UP) != 0,
                  let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), let m = i.ifa_netmask else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let n = Network(ip: ip, mask: mask)
            if mask != 0, !out.contains(where: { $0.ip == ip }) { out.append(n) }
        }
        return out
    }
}
