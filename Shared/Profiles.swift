import Foundation

struct Node: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    let kind: String
    let value: String
    var fromSubscription = false
    init(title: String, kind: String, value: String) {
        self.id = UUID()
        self.title = title
        self.kind = kind
        self.value = value
    }
    var identity: String {
        if value.first == "{" { return value }
        return String(value.prefix { $0 != "#" })
    }
}

struct ProfileList: Codable {
    var nodes: [Node] = []
    var selected: UUID?
    var subscription: String?
    // Optional fields keep lists saved by Veya 1.0 readable.
    var lastChecked: Date?
    var etag: String?
    var modified: String?
    var current: Node? { nodes.first { $0.id == selected } ?? nodes.first }
}

enum ProfileIssue: LocalizedError {
    case invalid, tooLarge, fetch, empty, save, load, denied
    var errorDescription: String? {
        switch self {
        case .invalid: return "Нужна ссылка на сервер, подписка HTTPS или JSON с выходами Xray."
        case .tooLarge: return "Лимит импорта — 2 МБ, 500 серверов и 64 КБ на один профиль."
        case .fetch: return "Не удалось загрузить подписку. Проверь ссылку и сеть. Переходы на другой сайт запрещены."
        case .empty: return "Поддерживаемых серверов нет. Старый список сохранён."
        case .save: return "Не удалось сохранить список на iPhone."
        case .load: return "Не удалось открыть сохранённые профили. Разблокируй устройство и перезапусти Veya."
        case .denied: return "Проверь разрешение на VPN и подпись приложения с расширением Packet Tunnel."
        }
    }
}

struct ImportResult {
    var nodes: [Node]
    var skipped: Int
    var containsJSON: Bool
    var subscription: String?
    var etag: String?
    var modified: String?
}

enum ProfileParser {
    static let limit = 2 * 1024 * 1024
    static let kinds = ["vless":"VLESS", "trojan":"Trojan", "ss":"Shadowsocks", "vmess":"VMess"]

    static func decode64(_ value: String) -> Data? {
        var s = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .components(separatedBy: .whitespacesAndNewlines).joined()
        s += String(repeating: "=", count: (4 - s.utf8.count % 4) % 4)
        return Data(base64Encoded: s)
    }

    static func unwrapped(_ source: String) -> String {
        var s = source.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["incy://add/", "incy://import/", "happ://add/"] where s.lowercased().hasPrefix(p) {
            s = String(s.dropFirst(p.count))
            if !s.contains("://") { s = s.removingPercentEncoding ?? s }
            break
        }
        return s
    }
    static func subscriptionURL(_ source: String) -> URL? {
        let s = unwrapped(source)
        guard s.utf8.count < 8192, s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let u = URL(string: s), u.scheme?.lowercased() == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil else { return nil }
        return u
    }
    private static func label(_ value: String?, _ fallback: String) -> String {
        guard let v = value, !v.isEmpty, !v.contains("://") else { return fallback }
        let clean = v.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let s = String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? fallback : String(s.prefix(72))
    }

    static func parse(_ source: String) throws -> ImportResult {
        guard source.utf8.count <= limit else { throw ProfileIssue.tooLarge }
        var s = unwrapped(source)
        if s.first == "\u{FEFF}" {s.removeFirst()}
        if !s.contains("://"), s.first != "{", s.first != "[", let raw = decode64(s),
           let decoded = String(data: raw, encoding: .utf8) {
            s = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let isJSON = s.first == "{" || s.first == "["
        var seen = Set<String>(), items = [Node](), skipped = 0
        func append(_ n: Node) throws {
            guard n.value.utf8.count <= 65536 else { throw ProfileIssue.tooLarge }
            guard seen.insert(n.identity).inserted else {skipped += 1;return}
            guard items.count < 500 else { throw ProfileIssue.tooLarge }
            items.append(n)
        }
        if isJSON {
            let obj = try JSONSerialization.jsonObject(with: Data(s.utf8))
            let configs = (obj as? [[String: Any]]) ?? (obj as? [String: Any]).map { [$0] } ?? []
            for config in configs {
                for var out in config["outbounds"] as? [[String: Any]] ?? [] {
                    guard let proto = out["protocol"] as? String,
                          let kind = kinds[proto == "shadowsocks" ? "ss" : proto],
                          out["settings"] != nil, out["proxySettings"] == nil else { skipped += 1; continue }
                    let stream = out["streamSettings"] as? [String: Any]
                    let sock = stream?["sockopt"] as? [String: Any]
                    guard sock?["dialerProxy"] == nil else { skipped += 1; continue }
                    let name = out.removeValue(forKey: "tag") as? String ?? config["remarks"] as? String
                    let data = try JSONSerialization.data(withJSONObject: ["outbounds":[out]], options: [.sortedKeys])
                    try append(Node(title: label(name,"Сервер \(items.count + 1)"), kind: kind, value: String(decoding: data, as: UTF8.self)))
                }
            }
        } else {
            for raw in s.split(whereSeparator: { $0.isNewline }) {
                let line = String(raw).trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") {continue}
                guard line.utf8.count <= 65536, !line.utf8.contains(0),
                      let split = line.range(of: "://"), split.lowerBound != line.startIndex,
                      let kind = kinds[String(line[..<split.lowerBound]).lowercased()] else {skipped += 1;continue}
                let payload = line[split.upperBound...].prefix { $0 != "#" }
                guard !payload.isEmpty else { skipped += 1;continue }
                var name: String?
                if let hash = line.firstIndex(of: "#") {
                    name = String(line[line.index(after:hash)...]).removingPercentEncoding
                }
                if kind == "VMess", let d = decode64(String(payload)),
                   let v = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    name = name ?? v["ps"] as? String
                } else if kind != "Shadowsocks" {
                    guard let c = URLComponents(string: String(line.prefix { $0 != "#" })),
                          c.host?.isEmpty == false, c.user?.isEmpty == false,
                          let port = c.port, (1...65535).contains(port) else { skipped += 1; continue }
                }
                try append(Node(title: label(name,"Сервер \(items.count + 1)"), kind: kind, value: line))
            }
        }
        guard !items.isEmpty else { throw ProfileIssue.empty }
        return ImportResult(nodes: items, skipped: skipped, containsJSON: isJSON, subscription:nil)
    }
}
