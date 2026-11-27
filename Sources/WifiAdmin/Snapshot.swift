import SwiftUI

/// `WifiAdmin --snapshot <dir>` renders the panel with made-up sample data to PNGs
/// (used for the README) and quits. No real network data is read or shown.
enum Snapshot {
    static var outputDir: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static var requested: Bool { outputDir != nil }

    @MainActor static func render(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let shots: [(String, PanelTab, ColorScheme)] = [
            ("overview-dark", .overview, .dark),
            ("overview-light", .overview, .light),
            ("devices-dark", .devices, .dark),
            ("devices-light", .devices, .light),
        ]
        for (name, tab, scheme) in shots {
            let m = demoMonitor()
            let panel = PanelView(initialTab: tab)
                .environmentObject(m)
                .environment(\.colorScheme, scheme)
                .environment(\.panelVisible, false) // render the resting frame of animations
                .environment(\.staticLayout, true)
                .background(scheme == .dark ? Color(red: 0.16, green: 0.16, blue: 0.17) : Color(red: 0.95, green: 0.95, blue: 0.96))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.1)))
                .compositingGroup()
                .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                .padding(28)
            let r = ImageRenderer(content: panel)
            r.scale = 2
            guard let cg = r.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
        }
    }

    @MainActor static func demoMonitor() -> Monitor {
        let m = Monitor(live: false)
        let now = Date()
        m.status = .online
        m.network = LocalNetwork(interface: "en0", ip: IPv4.parse("192.168.1.20")!, mask: 0xFFFF_FF00, gateway: "192.168.1.1")
        m.ssid = "Home Wi‑Fi"
        m.routerMs = 3
        m.downloadMbps = 182.4
        m.lastSpeedTest = now.addingTimeInterval(-120)
        m.lastScan = now.addingTimeInterval(-40)
        let lat: [Double] = [22, 25, 21, 24, 28, 23, 22, 31, 26, 24, 22, 21, 25, 64, 38, 27, 23, 22, 24, 26,
                             23, 21, 22, 25, 29, 24, 22, 23, 21, 24]
        m.samples = lat.enumerated().map { Sample(date: now.addingTimeInterval(Double($0.offset - 30) * 20), latencyMs: $0.element) }
        m.latencyMs = lat.last
        m.vendors = VendorDB(csv: """
        Registry,Assignment,Organization Name,Organization Address
        MA-L,2887BA,TP-Link Systems Inc,x
        MA-L,A8A795,LG Electronics,x
        MA-L,FC65DE,Amazon Technologies Inc.,x
        MA-L,8045DD,Intel Corporate,x
        """)
        func dev(_ ip: String, _ mac: String, _ label: String?, trusted: Bool = true, seen: Double = 0) -> Device {
            Device(mac: mac, ip: ip, hostname: nil, label: label, firstSeen: now.addingTimeInterval(-86400 * 3),
                   lastSeen: now.addingTimeInterval(-seen), trusted: trusted)
        }
        m.devices = [
            dev("192.168.1.1", "28:87:ba:00:00:01", "Router"),
            dev("192.168.1.12", "9e:12:34:00:00:05", nil, trusted: false),
            dev("192.168.1.20", "06:1a:2b:00:00:02", "This Mac"),
            dev("192.168.1.23", "a8:a7:95:00:00:03", nil),
            dev("192.168.1.31", "fc:65:de:00:00:04", "Kitchen speaker"),
            dev("192.168.1.48", "ba:45:67:00:00:06", "Living room iPad"),
            dev("192.168.1.57", "80:45:dd:00:00:07", nil, seen: 3600),
        ]
        m.events = [
            LogEvent(date: now.addingTimeInterval(-60), kind: .warn, text: "New device joined: Private address · 192.168.1.12"),
            LogEvent(date: now.addingTimeInterval(-120), kind: .info, text: "Speed test: 182.4 Mbps"),
            LogEvent(date: now.addingTimeInterval(-3 * 3600), kind: .good, text: "Internet back online (was down 4 min)"),
            LogEvent(date: now.addingTimeInterval(-3 * 3600 - 240), kind: .bad, text: "Internet down: Wi‑Fi and router are fine — the problem is your internet provider."),
        ]
        return m
    }
}
