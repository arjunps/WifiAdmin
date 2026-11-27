import SwiftUI
import ServiceManagement

@main
struct WifiAdminApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var monitor = Monitor(live: !Snapshot.requested)

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(monitor)
        } label: {
            MenuBarLabel().environmentObject(monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        if let dir = Snapshot.outputDir {
            Snapshot.render(to: dir)
            NSApp.terminate(nil)
            return
        }
        // First run: start at login (can be turned off in Settings).
        if !UserDefaults.standard.bool(forKey: "didSetupLoginItem") {
            UserDefaults.standard.set(true, forKey: "didSetupLoginItem")
            LoginItem.set(true)
        }
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: m.status.symbol)
            if m.untrustedOnline > 0 { Text("\(m.untrustedOnline)") }
        }
    }
}

// MARK: - Open at login

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Login item change failed: \(error)")
        }
    }
}

final class LoginItemModel: ObservableObject {
    @Published var on = LoginItem.isEnabled
    func toggle(_ v: Bool) { LoginItem.set(v); on = LoginItem.isEnabled }
}

// MARK: - View state
// View state lives in ObservableObjects because the Command Line Tools
// toolchain lacks the SwiftUI macro plugin that newer `@State` needs.

final class PanelUI: ObservableObject {
    @Published var tab: PanelTab = .overview
    @Published var editing: Device?
    @Published var newName = ""
    @Published var visible = false
}

final class Flag: ObservableObject { @Published var on = false }

enum PanelTab: Int, CaseIterable {
    case overview, devices, activity, settings
    var title: String { ["Overview", "Devices", "Activity", "Settings"][rawValue] }
    var icon: String { ["chart.bar.fill", "laptopcomputer.and.iphone", "waveform.path.ecg", "slider.horizontal.3"][rawValue] }
}

/// Orange that stays readable as text: system orange in dark mode, a darker amber in light mode.
func warnColor(_ scheme: ColorScheme) -> Color {
    scheme == .dark ? .orange : Color(red: 0.70, green: 0.31, blue: 0.0)
}

private let spring = Animation.spring(response: 0.32, dampingFraction: 0.72)

// MARK: - Motion helpers

/// True while the menu bar panel is on screen; looping animations pause otherwise.
private struct PanelVisibleKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var panelVisible: Bool {
        get { self[PanelVisibleKey.self] }
        set { self[PanelVisibleKey.self] = newValue }
    }
}

/// Snapshots can't draw scroll views, so they lay lists out flat.
private struct StaticLayoutKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var staticLayout: Bool {
        get { self[StaticLayoutKey.self] }
        set { self[StaticLayoutKey.self] = newValue }
    }
}

struct Scrolling<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.staticLayout) private var flat
    var body: some View {
        if flat { content } else { ScrollView { content }.scrollIndicators(.never) }
    }
}

/// Starts a repeating animation when the view appears; static under Reduce Motion
/// or while the panel is closed (so the app uses no CPU in the background).
struct Forever<Content: View>: View {
    let animation: Animation
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.panelVisible) private var visible

    var body: some View {
        if visible && !reduce {
            Looping(animation: animation, content: content)
        } else {
            content(false)
        }
    }

    private struct Looping: View {
        let animation: Animation
        let content: (Bool) -> Content
        @StateObject private var flag = Flag()
        var body: some View {
            content(flag.on)
                .onAppear { DispatchQueue.main.async { withAnimation(animation) { flag.on = true } } }
        }
    }
}

/// Fades + slides a view in when it first appears (used for staggered rows).
struct AppearIn: ViewModifier {
    var delay: Double = 0
    var dx: CGFloat = 0
    var dy: CGFloat = 6
    @StateObject private var flag = Flag()

    func body(content: Content) -> some View {
        content
            .opacity(flag.on ? 1 : 0)
            .offset(x: flag.on ? 0 : dx, y: flag.on ? 0 : dy)
            .onAppear { withAnimation(.spring(response: 0.35, dampingFraction: 0.8).delay(delay)) { flag.on = true } }
    }
}

extension View {
    func appearIn(delay: Double = 0, dx: CGFloat = 0, dy: CGFloat = 6) -> some View {
        modifier(AppearIn(delay: delay, dx: dx, dy: dy))
    }
}

/// A short horizontal shake at the start of each cycle.
struct ShakeEffect: GeometryEffect {
    var t: CGFloat
    var animatableData: CGFloat { get { t } set { t = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let phase = t < 0.15 ? t / 0.15 : 1
        let x = phase < 1 ? sin(phase * .pi * 4) * 2.2 * (1 - phase) : 0
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

struct Spinning<Content: View>: View {
    let active: Bool
    let content: Content
    init(_ active: Bool, @ViewBuilder content: () -> Content) { self.active = active; self.content = content() }
    var body: some View {
        if active {
            Forever(animation: .linear(duration: 0.9).repeatForever(autoreverses: false)) { on in
                content.rotationEffect(.degrees(on ? 360 : 0))
            }
        } else {
            content
        }
    }
}

struct BreathingDot: View {
    let color: Color
    let alive: Bool
    var body: some View {
        if alive {
            Forever(animation: .easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { on in
                Circle().fill(color).frame(width: 6, height: 6).opacity(on ? 0.35 : 1)
            }
        } else {
            Circle().fill(color).frame(width: 6, height: 6)
        }
    }
}

struct NewTag: View {
    var text = "NEW"
    var body: some View {
        Forever(animation: .easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { on in
            Text(text)
                .font(.system(size: 8.5, weight: .bold)).tracking(0.3)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.orange))
                .foregroundStyle(Color.black.opacity(0.85))
                .shadow(color: .orange.opacity(on ? 0 : 0.7), radius: on ? 5 : 0)
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject var m: Monitor
    @StateObject private var ui: PanelUI

    init(initialTab: PanelTab = .overview) {
        let ui = PanelUI()
        ui.tab = initialTab
        _ui = StateObject(wrappedValue: ui)
    }

    var body: some View {
        VStack(spacing: 8) {
            StatusHeader()
            MetricsRow()
            Sparkline(samples: Array(m.samples.suffix(30)), slowMs: m.slowLatencyMs)
                .frame(height: 34)
            TabBar(ui: ui)
            ZStack {
                switch ui.tab {
                case .overview: OverviewTab()
                case .devices: DevicesTab(ui: ui)
                case .activity: ActivityTab()
                case .settings: SettingsTab()
                }
            }
            .id(ui.tab)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity))
            .frame(height: 168, alignment: .top)
            .clipped()
            Footer()
        }
        .padding(10)
        .frame(width: 300)
        .environment(\.panelVisible, ui.visible)
        .onAppear { ui.visible = true }
        .onDisappear { ui.visible = false }
        .sheet(item: $ui.editing) { d in RenameSheet(d: d, ui: ui) }
    }
}

// MARK: Header

struct StatusIcon: View {
    let status: NetStatus
    let checking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack {
            Circle().fill(status.color.opacity(0.15))
            if case .online = status, !reduce {
                ripple(delay: 0)
                ripple(delay: 1.3)
            }
            glyph
        }
        .frame(width: 32, height: 32)
        .id(status.key)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    func ripple(delay: Double) -> some View {
        Forever(animation: .easeOut(duration: 2.6).repeatForever(autoreverses: false).delay(delay)) { on in
            Circle().stroke(status.color, lineWidth: 1.5)
                .scaleEffect(on ? 1.9 : 0.85).opacity(on ? 0 : 0.7)
        }
    }

    @ViewBuilder var glyph: some View {
        let img = Image(systemName: status.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(status.color)
        switch status {
        case .slow:
            Forever(animation: .easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on in
                img.scaleEffect(on ? 0.84 : 1)
            }
        case .offline:
            Forever(animation: .linear(duration: 2.8).repeatForever(autoreverses: false)) { on in
                img.modifier(ShakeEffect(t: on ? 1 : 0))
            }
        default:
            if #available(macOS 14.0, *) {
                img.symbolEffect(.variableColor.iterative, isActive: checking)
            } else {
                img
            }
        }
    }
}

struct StatusHeader: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        HStack(spacing: 9) {
            StatusIcon(status: m.status, checking: m.checking)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.status.title).font(.system(size: 13, weight: .semibold))
                    .id(m.status.key).transition(.opacity.combined(with: .offset(y: 4)))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            Button { Task { await m.checkConnectivity() } } label: {
                Spinning(m.checking) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold))
                }
                .frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle(radius: 6, padded: false))
            .foregroundStyle(.secondary)
            .help("Check now")
            .accessibilityLabel("Check now")
        }
        .animation(spring, value: m.status.key)
    }

    var subtitle: String {
        if let d = m.status.detail { return d }
        guard let n = m.network else { return "Looking for a network…" }
        return "\(m.ssid ?? "Wi‑Fi") · \(n.ipString)"
    }
}

// MARK: Metrics + sparkline

struct MetricsRow: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        let dl: Double? = m.speedTestRunning ? m.liveMbps : m.downloadMbps
        let offline: Bool = { if case .offline = m.status { return true }; return false }()
        HStack(spacing: 4) {
            Chip(label: "Down", value: offline ? nil : dl.map { $0 >= 100 ? String(format: "%.0f", $0) : String(format: "%.1f", $0) },
                 unit: "Mbps", warn: !m.speedTestRunning && (dl ?? .infinity) < m.slowMbps, pop: m.justMeasured)
            Chip(label: "Ping", value: offline ? nil : m.latencyMs.map { String(format: "%.0f", $0) },
                 unit: "ms", warn: (m.latencyMs ?? 0) > m.slowLatencyMs)
            Chip(label: "Router", value: m.routerMs.map { String(format: "%.0f", $0) }, unit: "ms",
                 warn: m.network?.gateway != nil && m.routerMs == nil)
            Chip(label: "Online", value: "\(m.devices.filter(\.isOnline).count)", unit: "dev", warn: m.untrustedOnline > 0)
        }
    }
}

struct Chip: View {
    @Environment(\.colorScheme) private var scheme
    let label: String
    let value: String?
    let unit: String
    var warn = false
    var pop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label.uppercased()).font(.system(size: 9, weight: .medium)).tracking(0.3).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value ?? "—").font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(warn ? warnColor(scheme) : Color.primary)
                    .contentTransitionNumeric()
                Text(unit).font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .scaleEffect(pop ? 1.18 : 1, anchor: .leading)
            .animation(.spring(response: 0.3, dampingFraction: 0.45), value: pop)
            .animation(.easeOut(duration: 0.25), value: value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }
}

extension View {
    @ViewBuilder func contentTransitionNumeric() -> some View {
        if #available(macOS 14.0, *) { self.contentTransition(.numericText()) } else { self }
    }
}

struct Sparkline: View {
    let samples: [Sample]
    let slowMs: Double

    var body: some View {
        let pad = max(0, 30 - samples.count)
        let peak = max(60, (samples.compactMap(\.latencyMs).max() ?? 0) * 1.15)
        GeometryReader { g in
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<30, id: \.self) { i in
                    let s: Sample? = i >= pad ? samples[i - pad] : nil
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color(s))
                        .frame(height: height(s, peak: peak, h: g.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: samples.map(\.id))
        .accessibilityElement().accessibilityLabel("Latency, last \(samples.count) checks")
    }

    func height(_ s: Sample?, peak: Double, h: CGFloat) -> CGFloat {
        guard let s else { return 2 }
        guard let v = s.latencyMs else { return h }
        return max(h * 0.08, min(h, h * v / peak))
    }
    func color(_ s: Sample?) -> Color {
        guard let s else { return Color.primary.opacity(0.08) }
        guard let v = s.latencyMs else { return Color.red.opacity(0.28) }
        return v > slowMs ? .orange : .accentColor
    }
}

// MARK: Tabs

struct TabBar: View {
    @EnvironmentObject var m: Monitor
    @ObservedObject var ui: PanelUI

    var body: some View {
        GeometryReader { g in
            let w = g.size.width / CGFloat(PanelTab.allCases.count)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.14))
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .frame(width: w)
                    .offset(x: w * CGFloat(ui.tab.rawValue))
                HStack(spacing: 0) {
                    ForEach(PanelTab.allCases, id: \.self) { t in
                        Button { withAnimation(spring) { ui.tab = t } } label: {
                            HStack(spacing: 3) {
                                if !(t == .devices && m.untrustedOnline > 0) {
                                    Image(systemName: t.icon).font(.system(size: 9, weight: .semibold))
                                }
                                Text(t.title).font(.system(size: 10.5, weight: .medium))
                                if t == .devices && m.untrustedOnline > 0 {
                                    Text("\(m.untrustedOnline)")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .frame(minWidth: 12, minHeight: 12)
                                        .background(Circle().fill(Color.orange))
                                        .foregroundStyle(Color.black.opacity(0.85))
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .foregroundStyle(ui.tab == t ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(ui.tab == t ? .isSelected : [])
                    }
                }
            }
        }
        .frame(height: 24)
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .animation(spring, value: m.untrustedOnline)
    }
}

// MARK: Overview

struct OverviewTab: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 0) {
            if case .offline(let reason) = m.status {
                HStack(spacing: 8) {
                    BreathingDot(color: .red, alive: true)
                    Text("Down for \(m.downSince.map { Monitor.duration(Date().timeIntervalSince($0)) } ?? "a moment") · \(reason)")
                        .font(.system(size: 11)).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.14)))
                .padding(.bottom, 4)
                .appearIn(dx: -8, dy: 0)
            }
            InfoRow("Router", m.network?.gateway ?? "—").appearIn(delay: 0.00)
            HoverRow {
                Text("Speed test").foregroundStyle(.secondary)
                Spacer()
                if m.speedTestRunning {
                    ProgressBar(value: m.speedProgress).frame(width: 70, height: 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .trailing)))
                    Text(String(format: "%.1f Mbps", m.liveMbps)).monospacedDigit().contentTransitionNumeric()
                } else if m.speedTestFailed {
                    Text("failed · tap Speed test").foregroundStyle(warnColor(scheme))
                } else if let mbps = m.downloadMbps, let at = m.lastSpeedTest {
                    Text(String(format: "%.1f Mbps", mbps)).monospacedDigit()
                        .foregroundStyle(mbps < m.slowMbps ? warnColor(scheme) : Color.primary)
                    Text("· \(ago(at))").foregroundStyle(.secondary)
                } else {
                    Text("not run yet").foregroundStyle(.secondary)
                }
            }
            .animation(spring, value: m.speedTestRunning)
            .appearIn(delay: 0.04)
            InfoRow("Device scan", m.scanning ? "scanning…" : (m.lastScan.map(ago) ?? "—")).appearIn(delay: 0.08)
            InfoRow("Slow means", String(format: "< %.0f Mbps · > %.0f ms", m.slowMbps, m.slowLatencyMs)).appearIn(delay: 0.12)
            InfoRow("Network", m.network.map { "\($0.cidr) · \($0.interface)" } ?? "—").appearIn(delay: 0.16)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11.5))
    }
}

struct InfoRow: View {
    let k: String, v: String
    init(_ k: String, _ v: String) { self.k = k; self.v = v }
    var body: some View {
        HoverRow {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).monospacedDigit().lineLimit(1)
        }
    }
}

struct HoverRow<Content: View>: View {
    var height: CGFloat = 26
    @ViewBuilder let content: Content
    @StateObject private var hover = Flag()
    var body: some View {
        HStack(spacing: 8) { content }
            .padding(.horizontal, 6)
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover.on ? 0.07 : 0)))
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover.on = h } }
    }
}

struct ProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(Color.accentColor).frame(width: g.size.width * value)
            }
        }
        .animation(.linear(duration: 0.1), value: value)
    }
}

func ago(_ d: Date) -> String {
    let s = Date().timeIntervalSince(d)
    if s < 10 { return "just now" }
    if s < 60 { return "\(Int(s)) s ago" }
    if s < 3600 { return "\(Int(s / 60)) min ago" }
    return "\(Int(s / 3600)) h ago"
}

func shortAgo(_ d: Date) -> String {
    let s = Date().timeIntervalSince(d)
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m" }
    if s < 86400 { return "\(Int(s / 3600))h" }
    return "\(Int(s / 86400))d"
}

// MARK: Devices

struct DevicesTab: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var ui: PanelUI

    var body: some View {
        if m.devices.isEmpty {
            VStack(spacing: 6) {
                Spinning(m.scanning) { Image(systemName: "scope").font(.system(size: 18)) }
                Text(m.scanning ? "Scanning the network…" : "No devices found yet").font(.system(size: 11.5))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Scrolling {
                LazyVStack(spacing: 0) {
                    if m.untrustedOnline > 0 {
                        HStack {
                            Text("\(m.untrustedOnline) device\(m.untrustedOnline == 1 ? "" : "s") you haven’t approved")
                                .font(.system(size: 11)).foregroundStyle(warnColor(scheme))
                            Spacer()
                            Button("Trust") { m.trustAll() }
                                .buttonStyle(HoverButtonStyle(radius: 5, fill: Color.orange.opacity(0.25)))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.leading, 8).padding(.trailing, 4).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.14)))
                        .padding(.bottom, 3)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    ForEach(Array(m.devices.enumerated()), id: \.element.id) { i, d in
                        DeviceRow(d: d, onRename: { ui.newName = d.label ?? d.hostname ?? m.vendor(for: d).map { "\($0) device" } ?? ""; ui.editing = d })
                            .appearIn(delay: min(0.3, Double(i) * 0.035), dx: -8, dy: 0)
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                }
            }
        }
    }
}

struct DeviceRow: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.staticLayout) private var flat
    let d: Device
    let onRename: () -> Void

    var vendor: String? { m.vendor(for: d) }
    var isRouter: Bool { d.ip == m.network?.gateway }
    var isSelf: Bool { d.ip == m.network?.ipString }

    var name: String {
        d.label ?? d.hostname ?? vendor.map { "\($0) device" } ?? "Unknown device"
    }

    var meta: String {
        let who = d.isPrivateMAC ? "Private address" : (vendor ?? (m.vendors == nil ? "Looking up vendor…" : "Unknown vendor"))
        if !d.isOnline { return "\(d.ip) · \(who) · seen \(ago(d.lastSeen))" }
        return "\(d.ip) · \(who)"
    }

    /// Best guess at the kind of device, from its role or maker.
    var symbol: String {
        if isRouter { return "wifi.router" }
        if isSelf { return "laptopcomputer" }
        if d.isPrivateMAC { return "iphone" }
        let v = (vendor ?? "").lowercased()
        func has(_ words: [String]) -> Bool { words.contains { v.contains($0) } }
        if has(["apple"]) { return "apple.logo" }
        if has(["tp-link", "netgear", "ubiquiti", "asustek", "d-link", "linksys", "mikrotik", "huawei", "zte", "arris", "eero", "nokia"]) { return "wifi.router" }
        if v == "lg" || v.hasPrefix("lg ") { return "tv" }
        if has(["samsung", "lg electronics", "sony", "vizio", "tcl", "hisense", "roku", "panasonic", "philips"]) { return "tv" }
        if has(["amazon", "google", "sonos", "bose"]) { return "homepod" }
        if has(["espressif", "tuya", "shelly", "xiaomi", "wyze", "ring", "nest"]) { return "lightbulb" }
        if has(["hewlett", "canon", "epson", "brother", "lexmark"]) { return "printer" }
        if has(["intel", "dell", "lenovo", "microsoft", "liteon", "azurewave", "realtek", "micro-star"]) { return "pc" }
        if has(["nintendo", "valve"]) { return "gamecontroller" }
        return "questionmark.circle"
    }

    var body: some View {
        HoverRow(height: 32) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07))
                    .frame(width: 24, height: 24)
                    .overlay(Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(d.isOnline ? Color.primary : Color.secondary))
                BreathingDot(color: d.isOnline ? .green : Color.secondary.opacity(0.6), alive: d.isOnline)
                    .padding(1.5).background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .offset(x: 3, y: 3)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    if !d.trusted { NewTag().transition(.scale.combined(with: .opacity)) }
                }
                Text(meta).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.25), value: meta)
            }
            Spacer(minLength: 0)
            if flat {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary).padding(.trailing, 4)
            } else {
            Menu {
                Button("Rename…", action: onRename)
                Button(d.trusted ? "Mark as unknown" : "Trust this device") {
                    withAnimation(spring) { m.setTrusted(d, !d.trusted) }
                }
                Button("Copy MAC address") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d.mac, forType: .string)
                }
                Divider()
                Button("Forget", role: .destructive) { withAnimation(spring) { m.forget(d) } }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary)
            .accessibilityLabel("Device options")
            }
        }
        .help("\(d.mac)\(vendor.map { " · " + $0 } ?? "")")
    }
}

struct RenameSheet: View {
    @EnvironmentObject var m: Monitor
    let d: Device
    @ObservedObject var ui: PanelUI
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name this device").font(.headline)
            Text("\(d.ip) · \(d.mac)").font(.caption).foregroundStyle(.secondary)
            TextField("e.g. Living room TV", text: $ui.newName).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { ui.editing = nil }
                Button("Save") { m.rename(d, ui.newName); m.setTrusted(d, true); ui.editing = nil }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14).frame(width: 260)
    }
}

// MARK: Activity

struct ActivityTab: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        Scrolling {
            LazyVStack(spacing: 0) {
                ForEach(Array(m.events.enumerated()), id: \.element.id) { i, e in
                    HoverRow {
                        Circle().fill(color(e.kind)).frame(width: 6, height: 6)
                        Text(e.text).font(.system(size: 11.5)).lineLimit(2)
                        Spacer(minLength: 4)
                        Text(shortAgo(e.date)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .appearIn(delay: min(0.3, Double(i) * 0.035), dx: -8, dy: 0)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .animation(spring, value: m.events.first?.id)
    }
    func color(_ k: LogEvent.Kind) -> Color {
        switch k { case .info: .secondary; case .good: .green; case .warn: .orange; case .bad: .red }
    }
}

// MARK: Settings

struct SettingsTab: View {
    @AppStorage("checkInterval") var checkInterval: Double = 20
    @AppStorage("scanInterval") var scanInterval: Double = 60
    @AppStorage("speedInterval") var speedInterval: Double = 15
    @AppStorage("slowMbps") var slowMbps: Double = 10
    @AppStorage("slowLatencyMs") var slowLatencyMs: Double = 250
    @AppStorage("notifyDevices") var notifyDevices = true
    @AppStorage("notifyOutage") var notifyOutage = true
    @AppStorage("notifySlow") var notifySlow = true
    @StateObject private var login = LoginItemModel()

    var body: some View {
        Scrolling {
            VStack(spacing: 0) {
                SectionLabel("General")
                SwitchRow("Open at login", isOn: Binding(get: { login.on }, set: { login.toggle($0) }))
                SectionLabel("Notify when")
                SwitchRow("A new device joins", isOn: $notifyDevices)
                SwitchRow("Internet goes down", isOn: $notifyOutage)
                SwitchRow("Internet is really slow", isOn: $notifySlow)
                SectionLabel("Slow means")
                StepRow("Download below", value: $slowMbps, unit: "Mbps", range: 1...500, step: { $0 < 20 ? 1 : 10 })
                StepRow("Latency above", value: $slowLatencyMs, unit: "ms", range: 50...2000, step: { _ in 50 })
                SectionLabel("Check every")
                StepRow("Connection", value: $checkInterval, unit: "s", range: 10...300, step: { _ in 10 })
                StepRow("Device scan", value: $scanInterval, unit: "s", range: 30...600, step: { _ in 30 })
                StepRow("Speed test", value: $speedInterval, unit: "min", range: 5...120, step: { _ in 5 })
            }
            .appearIn()
        }
    }
}

struct SectionLabel: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 9, weight: .medium)).tracking(0.4).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 2)
    }
}

struct SwitchRow: View {
    let label: String
    @Binding var isOn: Bool
    init(_ label: String, isOn: Binding<Bool>) { self.label = label; _isOn = isOn }
    var body: some View {
        HoverRow {
            Text(label).font(.system(size: 11.5))
            Spacer()
            Toggle(label, isOn: $isOn.animation(spring)).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }
}

struct StepRow: View {
    let label: String
    @Binding var value: Double
    let unit: String
    let range: ClosedRange<Double>
    let step: (Double) -> Double
    init(_ label: String, value: Binding<Double>, unit: String, range: ClosedRange<Double>, step: @escaping (Double) -> Double) {
        self.label = label; _value = value; self.unit = unit; self.range = range; self.step = step
    }
    var body: some View {
        HoverRow {
            Text(label).font(.system(size: 11.5))
            Spacer()
            HStack(spacing: 4) {
                stepButton("minus", "Decrease \(label)") { value = max(range.lowerBound, value - step(value - 1)) }
                Text("\(Int(value)) \(unit)").font(.system(size: 11.5)).monospacedDigit()
                    .frame(width: 56).contentTransitionNumeric()
                    .animation(.snappy(duration: 0.2), value: value)
                stepButton("plus", "Increase \(label)") { value = min(range.upperBound, value + step(value)) }
            }
        }
    }
    func stepButton(_ icon: String, _ a11y: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 8, weight: .bold)).frame(width: 18, height: 18)
        }
        .buttonStyle(HoverButtonStyle(radius: 5, fill: Color.primary.opacity(0.08)))
        .accessibilityLabel(a11y)
    }
}

// MARK: Footer

struct Footer: View {
    @EnvironmentObject var m: Monitor
    var body: some View {
        VStack(spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Button { Task { await m.runSpeedTest() } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "speedometer").font(.system(size: 10.5, weight: .semibold))
                        Text(m.speedTestRunning ? String(format: "%.0f Mbps", m.liveMbps) : "Speed test")
                            .monospacedDigit().contentTransitionNumeric()
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(alignment: .leading) {
                        GeometryReader { g in
                            Rectangle().fill(Color.accentColor.opacity(0.45))
                                .frame(width: g.size.width * (m.speedTestRunning ? m.speedProgress : 0))
                                .animation(.linear(duration: 0.1), value: m.speedProgress)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(HoverButtonStyle(radius: 6, fill: Color.primary.opacity(0.08), padded: false))
                .disabled(m.speedTestRunning)

                Button { Task { await m.scanDevices() } } label: {
                    HStack(spacing: 5) {
                        Spinning(m.scanning) { Image(systemName: "scope").font(.system(size: 10.5, weight: .semibold)) }
                        Text(m.scanning ? "Scanning" : "Scan")
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                }
                .buttonStyle(HoverButtonStyle(radius: 6, fill: Color.primary.opacity(0.08), padded: false))
                .disabled(m.scanning)

                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(HoverButtonStyle(radius: 6))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium))
        }
    }
}

struct HoverButtonStyle: ButtonStyle {
    var radius: CGFloat = 6
    var fill: Color = .clear
    var padded = true

    func makeBody(configuration: Configuration) -> some View {
        HoverButtonBody(configuration: configuration, radius: radius, fill: fill, padded: padded)
    }

    struct HoverButtonBody: View {
        let configuration: Configuration
        let radius: CGFloat
        let fill: Color
        let padded: Bool
        @StateObject private var hover = Flag()
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .padding(.horizontal, padded ? 8 : 0)
                .frame(minHeight: padded ? 22 : nil)
                .background(RoundedRectangle(cornerRadius: radius)
                    .fill(hover.on && enabled ? Color.primary.opacity(0.14) : fill))
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
                .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover.on = h } }
        }
    }
}
