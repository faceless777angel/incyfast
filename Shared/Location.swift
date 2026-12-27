import Foundation
import Network

struct LocationTarget: Hashable, Sendable {
    let host: String
    let port: UInt16

    init?(_ name: String?, _ port: Int?) {
        guard var name, !name.isEmpty, let port, let number = UInt16(exactly:port), number > 0 else {return nil}
        if name.hasPrefix("[") && name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        guard !name.isEmpty, name.utf8.count <= 253,
              name.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              name.rangeOfCharacter(from:.controlCharacters) == nil,
              !name.contains("/"), !name.contains("@") else {return nil}
        self.host = name.lowercased()
        self.port = number
    }

    static func parse(_ node: Node) -> LocationTarget? {
        let raw = node.identity
        let excluded = ["quic","kcp","mkcp","udp","hysteria","hysteria2"]
        if raw.first == "{" {
            guard let obj = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],
                  let out = (obj["outbounds"] as? [[String:Any]])?.first,
                  let settings = out["settings"] as? [String:Any] else {return nil}
            let stream = out["streamSettings"] as? [String:Any]
            if let network = stream?["network"] as? String, excluded.contains(network.lowercased()) {return nil}
            let entries = (settings["vnext"] as? [[String:Any]]) ?? (settings["servers"] as? [[String:Any]])
            let server = entries?.first ?? settings
            return LocationTarget(server["address"] as? String, server["port"] as? Int ?? Int(server["port"] as? String ?? ""))
        }
        guard let sep = raw.range(of:"://") else {return nil}
        let payload = String(raw[sep.upperBound...])
        if node.kind == "VMess", let decoded = ProfileParser.decode64(payload),
           let obj = try? JSONSerialization.jsonObject(with:decoded) as? [String:Any] {
            if let transport = obj["net"] as? String, excluded.contains(transport.lowercased()) {return nil}
            return LocationTarget(obj["add"] as? String, obj["port"] as? Int ?? Int(obj["port"] as? String ?? ""))
        }
        var link = raw
        if node.kind == "Shadowsocks", !payload.contains("@"),
           let d = ProfileParser.decode64(String(payload.prefix {$0 != "?"})),
           let full = String(data:d,encoding:.utf8), let last = full.lastIndex(of:"@") {
            link = "ss://u@" + full[full.index(after:last)...]
        }
        guard let c = URLComponents(string:link) else {return nil}
        if let network = c.queryItems?.first(where:{$0.name == "type"})?.value,
           excluded.contains(network.lowercased()) {return nil}
        return LocationTarget(c.host, c.port)
    }
}

struct LocationReport {
    let best: Node?
    let milliseconds: [UUID:Int]
    let checked: Int
    let total: Int
}

enum LocationPicker {
    // At most eight socket handshakes at once. The result order never
    // determines the list order. Duplicate host/port pairs share a sample.
    static func evaluate(_ nodes: [Node], using probe: @escaping @Sendable (LocationTarget) async -> Int?) async -> LocationReport {
        var order = [LocationTarget](), seen = Set<LocationTarget>()
        var targets = [UUID:LocationTarget]()
        for n in nodes {
            guard let endpoint = LocationTarget.parse(n) else {continue}
            targets[n.id] = endpoint
            if seen.insert(endpoint).inserted {order.append(endpoint)}
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + 9_000_000_000
        var results = [LocationTarget:Int]()
        var checked = 0
        await withTaskGroup(of: (LocationTarget,Int?).self) { group in
            var next = 0
            for key in order.prefix(8) {
                group.addTask { (key, await probe(key)) }
                next += 1
            }
            while let (key, ms) = await group.next() {
                if Task.isCancelled { group.cancelAll();break }
                checked += 1
                if let ms {results[key] = ms}
                if next < order.count && DispatchTime.now().uptimeNanoseconds < deadline {
                    let target = order[next]
                    group.addTask { (target, await probe(target)) }
                    next += 1
                }
            }
        }
        var times = [UUID:Int]()
        var winner: Node?
        var best = Int.max
        for n in nodes {
            guard let key = targets[n.id], let ms = results[key] else {continue}
            times[n.id] = ms
            if ms < best {best = ms;winner = n}
        }
        return LocationReport(best:winner, milliseconds:times, checked:checked, total:order.count)
    }

    private static let queue = DispatchQueue(label:"veya.location")
    static func measure(_ target: LocationTarget) async -> Int? {
        guard let port = NWEndpoint.Port(rawValue:target.port), !Task.isCancelled else {return nil}
        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(target.host),port:port,using:.tcp)
            let sample = Sample(connection,continuation)
            queue.async {sample.begin()}
        }
    }

    // The state callback and the deadline run on the same serial queue.
    private final class Sample: @unchecked Sendable {
        let connection: NWConnection
        var continuation: CheckedContinuation<Int?, Never>?
        var start: UInt64 = 0
        init(_ connection: NWConnection, _ completion: CheckedContinuation<Int?, Never>) {
            self.connection = connection
            continuation = completion
        }
        func begin() {
            start = DispatchTime.now().uptimeNanoseconds
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: finish(max(1,Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)))
                case .failed, .cancelled: finish(nil)
                default:break
                }
            }
            connection.start(queue: LocationPicker.queue)
            LocationPicker.queue.asyncAfter(deadline:.now()+1.6) { [weak self] in self?.finish(nil) }
        }
        func finish(_ ms: Int?) {
            guard let result = continuation else {return}
            continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            result.resume(returning:ms)
        }
    }
}
