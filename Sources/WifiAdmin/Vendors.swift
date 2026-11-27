import Foundation

/// MAC address → manufacturer, using the IEEE public OUI registry.
/// The list (~4 MB) is downloaded once, cached in Application Support and
/// refreshed every 30 days. Lookups happen locally.
struct VendorDB {
    private let table: [String: String]   // hex prefix (6, 7 or 9 chars) → short name
    var count: Int { table.count }

    static let sourceURL = URL(string: "https://standards-oui.ieee.org/oui/oui.csv")!
    static let cacheURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WifiAdmin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("oui.csv")
    }()

    /// Loads the cached list, downloading it first if missing or stale.
    static func load() async -> VendorDB? {
        let fm = FileManager.default
        let age = (try? fm.attributesOfItem(atPath: cacheURL.path)[.modificationDate] as? Date)
            .map { Date().timeIntervalSince($0) } ?? .infinity
        if age > 30 * 86400 {
            var req = URLRequest(url: sourceURL)
            req.timeoutInterval = 60
            if let (tmp, resp) = try? await URLSession.shared.download(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let data = try? Data(contentsOf: tmp), data.starts(with: Array("Registry".utf8)) {
                try? fm.removeItem(at: cacheURL)
                try? fm.moveItem(at: tmp, to: cacheURL)
            }
        }
        // The registry has a few non-UTF-8 bytes; decode leniently.
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return VendorDB(csv: String(decoding: data, as: UTF8.self))
    }

    init(csv: String) {
        var t: [String: String] = [:]
        t.reserveCapacity(50_000)
        for line in csv.split(whereSeparator: \.isNewline).dropFirst() {
            let f = Self.fields(line, max: 3)
            guard f.count == 3, !f[1].isEmpty, !f[2].isEmpty else { continue }
            t[f[1].uppercased()] = Self.shorten(f[2])
        }
        table = t
    }

    /// Longest matching prefix wins (MA-S 36-bit, MA-M 28-bit, MA-L 24-bit).
    func vendor(for mac: String) -> String? {
        let hex = mac.replacingOccurrences(of: ":", with: "").uppercased()
        for n in [9, 7, 6] where hex.count >= n {
            if let v = table[String(hex.prefix(n))] { return v }
        }
        return nil
    }

    /// Splits the first `max` CSV fields, honouring quotes.
    private static func fields(_ line: Substring, max: Int) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for ch in line {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == "," && !quoted {
                out.append(cur); cur = ""
                if out.count == max { return out }
                continue
            }
            cur.append(ch)
        }
        out.append(cur)
        return Array(out.prefix(max))
    }

    /// "TP-Link Systems Inc" → "TP-Link Systems", "Apple, Inc." → "Apple".
    static func shorten(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = ["inc", "inc.", "incorporated", "corp", "corp.", "corporation", "corporate", "co", "co.",
                        "ltd", "ltd.", "limited", "llc", "l.l.c.", "gmbh", "ag", "s.a.", "sa", "s.p.a.", "b.v.",
                        "bv", "plc", "pty", "oy", "ab", "a/s", "k.k.", "co.,ltd", "co.,ltd.", "co.ltd",
                        "technologies", "technology", "electronics", "international", "holdings", "group"]
        while true {
            let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
            guard let last = trimmed.split(separator: " ").last,
                  suffixes.contains(last.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",")))
                    || suffixes.contains(last.lowercased()),
                  trimmed.split(separator: " ").count > 1 else { s = trimmed; break }
            s = String(trimmed.dropLast(last.count))
        }
        return s.isEmpty ? raw : s
    }
}
