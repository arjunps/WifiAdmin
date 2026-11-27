import Foundation
import Network
import SwiftUI

struct Device: Codable, Identifiable, Hashable {
    var id: String { mac }
    let mac: String
    var ip: String
    var hostname: String?
    var label: String?
    var firstSeen: Date
    var lastSeen: Date
    var trusted: Bool

    var displayName: String { label ?? hostname ?? "Unknown device" }
    /// Phones and laptops use randomised ("private") MACs: locally administered bit set.
    var isPrivateMAC: Bool {
        guard let b = UInt8(mac.prefix(2), radix: 16) else { return false }
        return b & 0x02 != 0
    }
    var isOnline: Bool { Date().timeIntervalSince(lastSeen) < 180 }
}

struct LogEvent: Identifiable {
    enum Kind { case info, good, warn, bad }
    let id = UUID()
    var date = Date()
    let kind: Kind
    let text: String
}

struct Sample: Identifiable {
    let id = UUID()
    let date: Date
    let latencyMs: Double?
}

enum NetStatus: Equatable {
    case checking, online, slow(String), offline(String), captive

    var title: String {
        switch self {
        case .checking: return "Checking…"
        case .online: return "Internet is working"
        case .slow: return "Internet is slow"
        case .offline: return "Internet is down"
        case .captive: return "Sign-in required"
        }
    }
    var detail: String? {
        switch self {
        case .slow(let d), .offline(let d): return d
        case .captive: return "The Wi‑Fi network is showing a login page."
        default: return nil
        }
    }
    var key: String {
        switch self {
        case .checking: return "checking"
        case .online: return "online"
        case .slow: return "slow"
        case .offline: return "offline"
        case .captive: return "captive"
        }
    }
    var symbol: String {
        switch self {
        case .checking: return "wifi"
        case .online: return "wifi"
        case .slow: return "wifi.exclamationmark"
        case .offline, .captive: return "wifi.slash"
        }
    }
    var color: Color {
        switch self {
        case .checking: return .secondary
        case .online: return .green
        case .slow, .captive: return .orange
        case .offline: return .red
        }
    }
}

@MainActor
final class Monitor: ObservableObject {
    // Live state
    @Published var status: NetStatus = .checking
    @Published var network: LocalNetwork?
    @Published var ssid: String?
    @Published var latencyMs: Double?
    @Published var routerMs: Double?
    @Published var downloadMbps: Double?
    @Published var lastSpeedTest: Date?
    @Published var speedTestRunning = false
    @Published var speedProgress: Double = 0
    @Published var liveMbps: Double = 0
    @Published var justMeasured = false
    @Published var speedTestFailed = false
    @Published var checking = false
    @Published var scanning = false
    @Published var lastScan: Date?
    @Published var devices: [Device] = []
    @Published var events: [LogEvent] = []
    @Published var samples: [Sample] = []
    @Published var vendors: VendorDB?

    // Settings (persisted)
    @AppStorage("checkInterval") var checkInterval: Double = 20
    @AppStorage("scanInterval") var scanInterval: Double = 60
    @AppStorage("speedInterval") var speedInterval: Double = 15   // minutes
    @AppStorage("slowMbps") var slowMbps: Double = 10
    @AppStorage("slowLatencyMs") var slowLatencyMs: Double = 250
    @AppStorage("notifyDevices") var notifyDevices = true
    @AppStorage("notifyOutage") var notifyOutage = true
    @AppStorage("notifySlow") var notifySlow = true

    private var failures = 0
    @Published private(set) var downSince: Date?
    private var lastSlowAlert: Date?
    private var pathMonitor = NWPathMonitor()
    private var pathSatisfied = true
    private var tasks: [Task<Void, Never>] = []
    private let storeURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WifiAdmin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("devices.json")
    }()

    /// `live: false` builds an idle monitor (no checks, no saved data) for demo snapshots.
    init(live: Bool = true) {
        guard live else { return }
        loadDevices()
        Task { vendors = await Task.detached(priority: .utility) { await VendorDB.load() }.value }
        Notifier.shared.requestPermission()
        log(.info, "Wifi Admin started")

        pathMonitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.pathChanged(path) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "path"))

        tasks.append(loop { [weak self] in await self?.checkConnectivity(); return self?.checkInterval ?? 20 })
        tasks.append(loop { [weak self] in await self?.scanDevices(); return self?.scanInterval ?? 60 })
        tasks.append(loop(initialDelay: 5) { [weak self] in
            await self?.runSpeedTest(); return (self?.speedInterval ?? 15) * 60
        })
    }

    private func loop(initialDelay: Double = 0, _ body: @escaping () async -> Double) -> Task<Void, Never> {
        Task {
            if initialDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(initialDelay * 1e9)) }
            while !Task.isCancelled {
                let wait = await body()
                try? await Task.sleep(nanoseconds: UInt64(max(5, wait) * 1e9))
            }
        }
    }

    // MARK: Connectivity

    private func pathChanged(_ path: NWPath) {
        let ok = path.status == .satisfied
        guard ok != pathSatisfied else { return }
        pathSatisfied = ok
        if ok {
            log(.info, "Network connection restored, re-checking")
            Task { await checkConnectivity(); await scanDevices() }
        } else {
            goOffline(reason: "Your Mac is not connected to any network.")
        }
    }

    func checkConnectivity() async {
        checking = true
        defer { checking = false }
        let net = await Task.detached { NetInfo.current() }.value
        if net != network {
            network = net
            if let n = net { ssid = await Task.detached { NetInfo.ssid(interface: n.interface) }.value }
        }
        if let gw = net?.gateway {
            routerMs = await Task.detached { InternetChecker.pingMs(gw) }.value
        } else {
            routerMs = nil
        }

        let result = await InternetChecker.check()
        switch result {
        case .online(let ms):
            failures = 0
            latencyMs = ms
            addSample(ms)
            if let since = downSince {
                let mins = Self.duration(Date().timeIntervalSince(since))
                log(.good, "Internet back online (was down \(mins))")
                if notifyOutage { Notifier.shared.send(title: "✅ Internet is back", body: "Connection restored after \(mins).") }
                downSince = nil
            }
            if case .slow = status {} else { status = .online }
            evaluateSpeed()
        case .captivePortal:
            failures = 0
            addSample(nil)
            if status != .captive { log(.warn, "Captive portal detected") }
            status = .captive
        case .offline:
            failures += 1
            addSample(nil)
            latencyMs = nil
            if failures >= 2 {
                let reason: String
                if net == nil { reason = "Your Mac has no network address." }
                else if routerMs != nil { reason = "Wi‑Fi and router are fine — the problem is your internet provider." }
                else { reason = "Can't reach the router — Wi‑Fi problem or router is off." }
                goOffline(reason: reason)
            }
        }
    }

    private func goOffline(reason: String) {
        if case .offline = status { status = .offline(reason); return }
        status = .offline(reason)
        downSince = Date()
        log(.bad, "Internet down: \(reason)")
        if notifyOutage { Notifier.shared.send(title: "🚫 Internet is down", body: reason) }
    }

    // MARK: Speed

    func runSpeedTest() async {
        guard !speedTestRunning else { return }
        if case .offline = status { return }
        speedTestRunning = true
        speedProgress = 0
        liveMbps = 0
        defer { speedTestRunning = false; speedProgress = 0 }
        let tester = SpeedTester { [weak self] fraction, mbps in
            Task { @MainActor in
                guard let self, self.speedTestRunning else { return }
                self.speedProgress = fraction
                self.liveMbps = mbps
            }
        }
        if let mbps = await tester.run() {
            speedTestFailed = false
            downloadMbps = mbps
            lastSpeedTest = Date()
            justMeasured = true
            Task { try? await Task.sleep(nanoseconds: 600_000_000); justMeasured = false }
            log(.info, String(format: "Speed test: %.1f Mbps", mbps))
            evaluateSpeed()
        } else {
            speedTestFailed = true
            log(.warn, "Speed test failed — test servers unreachable")
        }
    }

    private func evaluateSpeed() {
        if case .offline = status { return }  // recovery handled in checkConnectivity
        var problems: [String] = []
        if let d = downloadMbps, d < slowMbps {
            problems.append(String(format: "Download %.1f Mbps (below %.0f)", d, slowMbps))
        }
        let recent = samples.suffix(3).compactMap(\.latencyMs)
        if recent.count >= 3, let med = recent.sorted()[safe: 1], med > slowLatencyMs {
            problems.append(String(format: "Latency %.0f ms (above %.0f)", med, slowLatencyMs))
        }

        if problems.isEmpty {
            if case .slow = status { log(.good, "Speed back to normal") }
            status = .online
        } else {
            let detail = problems.joined(separator: " · ")
            let wasSlow: Bool = { if case .slow = status { return true }; return false }()
            status = .slow(detail)
            if !wasSlow {
                log(.warn, "Slow internet: \(detail)")
                let cooled = lastSlowAlert.map { Date().timeIntervalSince($0) > 30 * 60 } ?? true
                if notifySlow && cooled {
                    lastSlowAlert = Date()
                    Notifier.shared.send(title: "🐢 Internet is really slow", body: detail)
                }
            }
        }
    }

    private func addSample(_ ms: Double?) {
        samples.append(Sample(date: Date(), latencyMs: ms))
        if samples.count > 90 { samples.removeFirst(samples.count - 90) }
    }

    // MARK: Devices

    func scanDevices() async {
        guard !scanning, let net = network ?? NetInfo.current() else { return }
        scanning = true
        defer { scanning = false; lastScan = Date() }
        let entries = await Task.detached { DeviceScanner.scan(net) }.value
        let firstRun = devices.isEmpty
        let now = Date()
        var newOnes: [Device] = []

        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
        for e in entries {
            if let i = devices.firstIndex(where: { $0.mac == e.mac }) {
                devices[i].ip = e.ip
                devices[i].lastSeen = now
                if devices[i].label == nil && e.ip == net.ipString { devices[i].label = "This Mac"; devices[i].trusted = true }
            } else {
                let isSelf = e.ip == net.ipString
                let d = Device(mac: e.mac, ip: e.ip, hostname: nil,
                               label: isSelf ? "This Mac" : (e.ip == net.gateway ? "Router" : nil),
                               firstSeen: now, lastSeen: now, trusted: firstRun || isSelf)
                devices.append(d)
                newOnes.append(d)
            }
        }
        sortDevices()
        }
        saveDevices()

        if firstRun && !newOnes.isEmpty {
            log(.info, "Learned \(newOnes.count) existing devices on the network")
        } else {
            for d in newOnes {
                log(.warn, "New device joined: \(vendorLabel(d)) · \(d.ip)")
            }
        }
        // Resolve hostnames, then notify so the alert can name the device.
        for d in newOnes {
            let name = await Task.detached { DeviceScanner.reverseDNS(d.ip) }.value
            if let name, let i = devices.firstIndex(where: { $0.mac == d.mac }) {
                devices[i].hostname = name
            }
            if !firstRun && notifyDevices {
                let who = name ?? vendor(for: d).map { "\($0) device" } ?? "Unknown device"
                Notifier.shared.send(title: "📶 New device on your Wi‑Fi",
                                     body: "\(who) — \(d.ip)\n\(d.isPrivateMAC ? "Private (randomised) address" : "MAC \(d.mac)")")
            }
        }
        if !newOnes.isEmpty { saveDevices() }
    }

    /// Manufacturer from the MAC prefix; nil for private (randomised) addresses.
    func vendor(for d: Device) -> String? {
        d.isPrivateMAC ? nil : vendors?.vendor(for: d.mac)
    }
    func vendorLabel(_ d: Device) -> String {
        if d.isPrivateMAC { return "Private address" }
        return vendor(for: d) ?? "Unknown vendor"
    }

    func setTrusted(_ d: Device, _ v: Bool) { mutate(d) { $0.trusted = v } }
    func rename(_ d: Device, _ name: String) {
        let t = name.trimmingCharacters(in: .whitespaces)
        mutate(d) { $0.label = t.isEmpty ? nil : t }
    }
    func forget(_ d: Device) { devices.removeAll { $0.mac == d.mac }; saveDevices() }
    func trustAll() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { for i in devices.indices { devices[i].trusted = true } }
        saveDevices()
    }

    private func mutate(_ d: Device, _ f: (inout Device) -> Void) {
        guard let i = devices.firstIndex(where: { $0.mac == d.mac }) else { return }
        f(&devices[i]); saveDevices()
    }

    private func sortDevices() {
        devices.sort { a, b in
            if a.isOnline != b.isOnline { return a.isOnline }
            return (IPv4.parse(a.ip) ?? 0) < (IPv4.parse(b.ip) ?? 0)
        }
    }

    private func loadDevices() {
        guard let data = try? Data(contentsOf: storeURL),
              let list = try? JSONDecoder().decode([Device].self, from: data) else { return }
        devices = list
    }

    private func saveDevices() {
        if let data = try? JSONEncoder().encode(devices) { try? data.write(to: storeURL, options: .atomic) }
    }

    // MARK: Helpers

    var untrustedOnline: Int { devices.filter { !$0.trusted && $0.isOnline }.count }

    func log(_ kind: LogEvent.Kind, _ text: String) {
        events.insert(LogEvent(kind: kind, text: text), at: 0)
        if events.count > 100 { events.removeLast() }
    }

    static func duration(_ s: TimeInterval) -> String {
        if s < 60 { return "\(Int(s))s" }
        if s < 3600 { return "\(Int(s / 60)) min" }
        return String(format: "%.1f h", s / 3600)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
