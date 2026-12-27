import Foundation
import NetworkExtension
import Darwin

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lifecycle = DispatchQueue(label: "veya.lifecycle")
    private let upstream = DispatchQueue(label: "veya.up", qos: .userInitiated)
    private let downstream = DispatchQueue(label: "veya.down", qos: .userInitiated)
    private var generation: Int64 = 0
    private var pending: ((Error?) -> Void)?

    private func failure(_ code: Int) -> NSError {
        NSError(domain: "Veya.Tunnel", code: code, userInfo: [
            NSLocalizedDescriptionKey: code == 1 ? "Запусти VPN из Veya." : "Проверь настройки сервера в Veya."
        ])
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        guard let link = options?["profile"] as? String, !link.isEmpty,
              !link.utf8.contains(0), link.utf8.count <= 65536 else {
            completionHandler(failure(1))
            return
        }
        lifecycle.async {
            guard self.generation == 0 else { completionHandler(self.failure(2)); return }
            let serial = link.withCString { VeyaStart($0) }
            guard serial > 0 else { completionHandler(self.failure(3)); return }
            self.generation = serial
            self.pending = completionHandler

            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
            settings.mtu = 1400
            let v4 = NEIPv4Settings(addresses: ["10.88.0.2"], subnetMasks: ["255.255.255.252"])
            v4.includedRoutes = [NEIPv4Route.default()]
            settings.ipv4Settings = v4
            let v6 = NEIPv6Settings(addresses: ["fd70:7665:7961::2"], networkPrefixLengths: [64])
            v6.includedRoutes = [NEIPv6Route.default()]
            settings.ipv6Settings = v6
            let dns = NEDNSSettings(servers: ["1.1.1.1", "1.0.0.1"])
            dns.matchDomains = [""]
            settings.dnsSettings = dns
            self.setTunnelNetworkSettings(settings) { error in
                self.lifecycle.async {
                    guard self.generation == serial, let finish = self.pending else { return }
                    self.pending = nil
                    if let error = error {
                        self.generation = 0
                        VeyaStop()
                        finish(error)
                        return
                    }
                    self.downstream.async { self.pumpResponses(serial) }
                    self.readNext(serial)
                    finish(nil)
                }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lifecycle.async {
            self.generation = 0
            VeyaStop()
            let finish = self.pending
            self.pending = nil
            finish?(self.failure(4))
            completionHandler()
        }
    }

    private func ended(_ serial: Int64) {
        lifecycle.async {
            guard self.generation == serial else { return }
            self.generation = 0
            VeyaStop()
            self.cancelTunnelWithError(self.failure(5))
        }
    }

    private func readNext(_ serial: Int64) {
        packetFlow.readPackets { [weak self] packets, _ in
            guard let self else { return }
            self.upstream.async {
                guard self.submit(packets, serial) else { self.ended(serial); return }
                self.lifecycle.async {
                    if self.generation == serial { self.readNext(serial) }
                }
            }
        }
    }

    private func submit(_ packets: [Data], _ serial: Int64) -> Bool {
        var buffer = Data()
        buffer.reserveCapacity(min(65536, packets.count * 1402))
        func flush() -> Bool {
            if buffer.isEmpty { return true }
            let ok = buffer.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                VeyaSubmit(serial, b.baseAddress, Int32(b.count)) == 1
            }
            buffer.removeAll(keepingCapacity: true)
            return ok
        }
        for packet in packets {
            guard (1...2048).contains(packet.count) else { return false }
            if buffer.count + 2 + packet.count > 65536, !flush() { return false }
            buffer.append(UInt8(packet.count >> 8))
            buffer.append(UInt8(truncatingIfNeeded: packet.count))
            buffer.append(packet)
        }
        return flush()
    }

    private func pumpResponses(_ serial: Int64) {
        let capacity = 65536
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buf.deallocate() }
        let ipv4 = NSNumber(value: AF_INET), ipv6 = NSNumber(value: AF_INET6)
        while true {
            let n = Int(VeyaReceive(serial, buf, Int32(capacity)))
            guard n > 0, n <= capacity else { break }
            let ok: Bool = autoreleasepool {
                var data = [Data](), families = [NSNumber]()
                var pos = 0
                while pos + 2 <= n {
                    let size = Int(buf[pos]) * 256 + Int(buf[pos + 1])
                    pos += 2
                    guard size > 0, pos + size <= n else { return false }
                    switch buf[pos] >> 4 {
                    case 4: families.append(ipv4)
                    case 6: families.append(ipv6)
                    default: return false
                    }
                    data.append(Data(bytes: buf + pos, count: size))
                    pos += size
                }
                guard pos == n else { return false }
                return packetFlow.writePackets(data, withProtocols: families)
            }
            if !ok { break }
        }
        ended(serial)
    }
}
