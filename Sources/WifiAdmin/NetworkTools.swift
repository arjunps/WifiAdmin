import Foundation
import Darwin

// MARK: - Shell helper

enum Shell {
    /// Runs a binary and returns stdout. Blocking: call off the main thread.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 10) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return "" }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Local network info

struct LocalNetwork: Equatable {
    let interface: String
    let ip: UInt32
    let mask: UInt32
    var gateway: String?

    var ipString: String { IPv4.string(ip) }
    var prefixLength: Int { mask.nonzeroBitCount }
    var cidr: String { "\(IPv4.string(ip & mask))/\(prefixLength)" }

    /// Host addresses to probe. Large subnets are clamped to the /24 around us.
    var scanHosts: [UInt32] {
        var m = mask
        if (~m) > 1023 { m = 0xFFFF_FF00 }
        let net = ip & m
        let bcast = net | ~m
        guard bcast > net + 1 else { return [] }
        return Array((net + 1)..<bcast).filter { $0 != ip }
    }
}

enum IPv4 {
    static func string(_ v: UInt32) -> String {
        "\(v >> 24 & 0xFF).\(v >> 16 & 0xFF).\(v >> 8 & 0xFF).\(v & 0xFF)"
    }
    static func parse(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 < 256 }) else { return nil }
        return parts[0] << 24 | parts[1] << 16 | parts[2] << 8 | parts[3]
    }
}

enum NetInfo {
    static func defaultRoute() -> (interface: String?, gateway: String?) {
        let out = Shell.run("/sbin/route", ["-n", "get", "default"], timeout: 3)
        var iface: String?, gw: String?
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("interface:") { iface = t.dropFirst(10).trimmingCharacters(in: .whitespaces) }
            if t.hasPrefix("gateway:") { gw = t.dropFirst(8).trimmingCharacters(in: .whitespaces) }
        }
        return (iface, gw)
    }

    static func current() -> LocalNetwork? {
        let route = defaultRoute()
        let preferred = route.interface ?? "en0"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var found: [LocalNetwork] = []
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let nm = ifa.ifa_netmask else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: ifa.ifa_name)
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            found.append(LocalNetwork(interface: name, ip: ip, mask: mask, gateway: nil))
        }
        var net = found.first(where: { $0.interface == preferred })
            ?? found.first(where: { $0.interface.hasPrefix("en") })
        net?.gateway = route.gateway.flatMap { IPv4.parse($0) != nil ? $0 : nil }
        return net
    }

    /// Wi‑Fi network name. macOS only reveals it to apps with Location access,
    /// so this often returns nil; we try the system tool as a best effort.
    static func ssid(interface: String) -> String? {
        let out = Shell.run("/usr/sbin/ipconfig", ["getsummary", interface], timeout: 3)
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("SSID :") {
                let v = t.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if !v.isEmpty && v != "<redacted>" { return v }
            }
        }
        return nil
    }
}

// MARK: - Device discovery (ARP sweep)

struct ARPEntry { let ip: String; let mac: String }

enum DeviceScanner {
    /// Pokes every address in the subnet with a tiny UDP packet so the kernel
    /// ARPs for it, then reads the ARP table. No root needed.
    static func scan(_ net: LocalNetwork) -> [ARPEntry] {
        sweep(net.scanHosts)
        Thread.sleep(forTimeInterval: 2.5)
        return readARP(interface: net.interface, subnet: net)
    }

    private static func sweep(_ hosts: [UInt32]) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var byte: UInt8 = 0
        for h in hosts {
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = in_port_t(9).bigEndian // discard port
            sa.sin_addr.s_addr = h.bigEndian
            withUnsafePointer(to: &sa) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = sendto(fd, &byte, 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            usleep(1500)
        }
    }

    static func readARP(interface: String, subnet: LocalNetwork) -> [ARPEntry] {
        let direct = readARPSysctl(interface: interface).filter { e in
            guard let v = IPv4.parse(e.ip) else { return false }
            return v & subnet.mask == subnet.ip & subnet.mask && v != (subnet.ip & subnet.mask) | ~subnet.mask
                && e.mac != "ff:ff:ff:ff:ff:ff"
        }
        if !direct.isEmpty { return direct }
        let out = Shell.run("/usr/sbin/arp", ["-an"], timeout: 5)
        var result: [ARPEntry] = []
        // Format: ? (192.168.1.1) at a0:b1:c2:d3:e4:f5 on en0 ifscope [ethernet]
        for line in out.split(separator: "\n") {
            let s = String(line)
            guard s.contains(" on \(interface) "), !s.contains("incomplete"),
                  let o = s.firstIndex(of: "("), let c = s.firstIndex(of: ")") else { continue }
            let ip = String(s[s.index(after: o)..<c])
            let parts = s.components(separatedBy: " at ")
            guard parts.count > 1, let macRaw = parts[1].split(separator: " ").first else { continue }
            let mac = normalizeMAC(String(macRaw))
            guard mac != "ff:ff:ff:ff:ff:ff", let ipv = IPv4.parse(ip),
                  ipv & subnet.mask == subnet.ip & subnet.mask,
                  ipv != (subnet.ip & subnet.mask) | ~subnet.mask else { continue }
            result.append(ARPEntry(ip: ip, mac: mac))
        }
        return result
    }

    /// Reads the kernel neighbour (ARP) table the same way `arp -an` does.
    static func readARPSysctl(interface: String) -> [ARPEntry] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0, len > 0 else { return [] }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return [] }

        var result: [ARPEntry] = []
        buf.withUnsafeBytes { raw in
            var off = 0
            let hdrSize = MemoryLayout<rt_msghdr>.size
            while off + hdrSize <= len {
                let hdr = raw.loadUnaligned(fromByteOffset: off, as: rt_msghdr.self)
                let msgLen = Int(hdr.rtm_msglen)
                guard msgLen > 0 else { break }
                defer { off += msgLen }
                let sinOff = off + hdrSize
                guard sinOff + MemoryLayout<sockaddr_in>.size <= len else { continue }
                let sin = raw.loadUnaligned(fromByteOffset: sinOff, as: sockaddr_in.self)
                let saLen = Int(sin.sin_len)
                let sdlOff = sinOff + (saLen > 0 ? (1 + ((saLen - 1) | 3)) : 4)
                guard sdlOff + 8 <= off + msgLen else { continue }
                let sdl = raw.loadUnaligned(fromByteOffset: sdlOff, as: sockaddr_dl.self)
                guard sdl.sdl_alen == 6 else { continue } // incomplete entry
                var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
                guard if_indextoname(UInt32(sdl.sdl_index), &nameBuf) != nil,
                      String(cString: nameBuf) == interface else { continue }
                let macStart = sdlOff + 8 + Int(sdl.sdl_nlen) // 8 = offset of sdl_data
                guard macStart + 6 <= off + msgLen else { continue }
                let mac = (0..<6).map { String(format: "%02x", raw[macStart + $0]) }.joined(separator: ":")
                let ip = IPv4.string(UInt32(bigEndian: sin.sin_addr.s_addr))
                result.append(ARPEntry(ip: ip, mac: mac))
            }
        }
        return result
    }

    /// arp prints "a:b:c..." without zero padding; normalise to "0a:0b:0c...".
    static func normalizeMAC(_ m: String) -> String {
        m.split(separator: ":").map { $0.count == 1 ? "0\($0)" : String($0) }.joined(separator: ":").lowercased()
    }

    static func reverseDNS(_ ip: String) -> String? {
        var sa = sockaddr_in()
        sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        sa.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &sa.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = withUnsafePointer(to: &sa) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard rc == 0 else { return nil }
        let name = String(cString: host)
        return name.hasSuffix(".") ? String(name.dropLast()) : name
    }
}

// MARK: - Internet health

enum InternetChecker {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        c.urlCache = nil
        c.timeoutIntervalForRequest = 6
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    enum Result { case online(latencyMs: Double), captivePortal, offline }

    /// Hits two independent endpoints; online if either answers correctly.
    static func check() async -> Result {
        async let a = probe(URL(string: "http://captive.apple.com/hotspot-detect.html")!, expect: "Success")
        async let b = probe(URL(string: "https://1.1.1.1/cdn-cgi/trace")!, expect: "fl=")
        let (ra, rb) = await (a, b)
        let times = [ra, rb].compactMap { r -> Double? in if case .online(let t) = r { return t }; return nil }
        if let best = times.min() { return .online(latencyMs: best) }
        if case .captivePortal = ra { return .captivePortal }
        return .offline
    }

    private static func probe(_ url: URL, expect: String) async -> Result {
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        let start = Date()
        do {
            let (data, resp) = try await session.data(for: req)
            let ms = Date().timeIntervalSince(start) * 1000
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return .captivePortal }
            return String(decoding: data, as: UTF8.self).contains(expect) ? .online(latencyMs: ms) : .captivePortal
        } catch {
            return .offline
        }
    }

    /// Downloads a test payload and returns Mbps.
    static func downloadSpeed(bytes: Int = 15_000_000) async -> Double? {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 40
        let s = URLSession(configuration: c)
        defer { s.finishTasksAndInvalidate() }
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(bytes)") else { return nil }
        let start = Date()
        do {
            let (data, resp) = try await s.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 else { return nil }
            let secs = Date().timeIntervalSince(start)
            return Double(data.count) * 8 / secs / 1_000_000
        } catch {
            return nil
        }
    }

    /// Average ping to the router in ms — tells Wi‑Fi problems apart from ISP problems.
    static func pingMs(_ host: String) -> Double? {
        let out = Shell.run("/sbin/ping", ["-c", "3", "-i", "0.3", "-t", "3", "-q", host], timeout: 5)
        // round-trip min/avg/max/stddev = 1.9/3.4/5.0/1.2 ms
        guard let line = out.split(separator: "\n").first(where: { $0.contains("min/avg") }),
              let eq = line.split(separator: "=").last else { return nil }
        let nums = eq.trimmingCharacters(in: .whitespaces).split(separator: "/")
        return nums.count > 1 ? Double(nums[1]) : nil
    }
}

// MARK: - Speed test with live progress

/// Downloads test data and reports progress + running Mbps as bytes arrive.
/// Each download stops at `bytes` or `maxSeconds`, whichever comes first. If a
/// server refuses (Cloudflare rate-limits with HTTP 403), the next one is tried.
final class SpeedTester: NSObject, URLSessionDataDelegate {
    private let bytes: Int
    private let maxSeconds: TimeInterval
    private let onProgress: (Double, Double) -> Void
    private var received = 0
    private var start = Date()
    private var firstByte: Date?
    private var lastReport = Date.distantPast
    private var stoppedEarly = false
    private var continuation: CheckedContinuation<Double?, Never>?

    static func servers(bytes: Int) -> [URL] {
        [
            "https://speed.cloudflare.com/__down?bytes=\(bytes)",
            "https://fsn1-speed.hetzner.com/100MB.bin",
            "https://proof.ovh.net/files/10Mb.dat",
        ].compactMap(URL.init(string:))
    }

    init(bytes: Int = 15_000_000, maxSeconds: TimeInterval = 10,
         onProgress: @escaping (_ fraction: Double, _ mbps: Double) -> Void) {
        self.bytes = bytes
        self.maxSeconds = maxSeconds
        self.onProgress = onProgress
    }

    func run() async -> Double? {
        for url in Self.servers(bytes: bytes) {
            if let mbps = await download(url) { return mbps }
        }
        return nil
    }

    private func download(_ url: URL) async -> Double? {
        received = 0
        firstByte = nil
        stoppedEarly = false
        lastReport = .distantPast
        return await withCheckedContinuation { c in
            continuation = c
            let cfg = URLSessionConfiguration.ephemeral
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = maxSeconds + 10
            let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            start = Date()
            session.dataTask(with: url).resume()
        }
    }

    /// Measured from the first byte, so connection setup doesn't drag the number down.
    private var mbps: Double {
        let secs = max(0.05, Date().timeIntervalSince(firstByte ?? start))
        return Double(received) * 8 / secs / 1_000_000
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        completionHandler((200..<300).contains(code) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if firstByte == nil { firstByte = Date() }
        received += data.count
        let elapsed = Date().timeIntervalSince(firstByte ?? start)
        if Date().timeIntervalSince(lastReport) > 0.08 {
            lastReport = Date()
            let fraction = max(Double(received) / Double(bytes), elapsed / maxSeconds)
            onProgress(min(1, fraction), mbps)
        }
        if received >= bytes || elapsed >= maxSeconds {
            stoppedEarly = true
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let ok = (error == nil || stoppedEarly) && received > 500_000
        let result = ok ? mbps : nil
        session.finishTasksAndInvalidate()
        continuation?.resume(returning: result)
        continuation = nil
    }
}
