import Foundation
import NetworkExtension
import Combine

@MainActor
final class Session: ObservableObject {
    @Published private(set) var profiles = ProfileList()
    @Published private(set) var busy = true
    @Published private(set) var available = false
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published var issue: String?
    @Published var preview: ImportResult?
    private var manager: NETunnelProviderManager?
    private var observer: AnyCancellable?
    private var expected = false
    private var providerID: String { (Bundle.main.bundleIdentifier ?? "app.veya.mobile") + ".Tunnel" }

    var idle: Bool {status == .disconnected || status == .invalid}
    var editable: Bool {available && idle && !busy}
    var active: Bool {status == .connected || status == .reasserting}
    var top: String {
        switch status {
        case .connected: return "Туннель включён"
        case .connecting: return "Подключение…"
        case .disconnecting: return "Отключение…"
        case .reasserting: return "Восстанавливаем связь…"
        default: return busy ? "Подготовка…" : "Отключено"
        }
    }
    private func bind(_ m: NETunnelProviderManager) {
        manager = m
        status = m.connection.status
        observer = NotificationCenter.default.publisher(for: .NEVPNStatusDidChange, object: m.connection)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.sync() }
            }
    }
    func sync() {
        guard let connection = manager?.connection else { return }
        status = connection.status
        if idle && expected && !busy {
            expected = false
            issue = "Туннель закрылся. Проверь, что профиль поддерживается, а приложение и расширение подписаны с правом Packet Tunnel."
        }
    }
    func prepare() async {
        guard !available else {return}
        busy = true
        defer {busy = false}
        do { profiles = try await Vault.read() }
        catch {issue = ProfileIssue.load.localizedDescription;return}
        available = true
        let known = try? await existing()
        if let m = known { bind(m) }
    }
    private func existing() async throws -> NETunnelProviderManager? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        return managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID }
    }
    func toggle() {
        guard !busy else {return}
        if !idle {
            expected = false
            manager?.connection.stopVPNTunnel()
            return
        }
        guard let node = profiles.current else {return}
        busy = true
        Task {
            defer {busy = false}
            do {
                let m: NETunnelProviderManager
                if let known = manager {
                    m = known
                } else {
                    let found = try await existing()
                    m = found ?? NETunnelProviderManager()
                }
                if m.protocolConfiguration == nil || !m.isEnabled {
                    let proto = NETunnelProviderProtocol()
                    proto.providerBundleIdentifier = providerID
                    proto.serverAddress = "Veya"
                    proto.disconnectOnSleep = false
                    m.protocolConfiguration = proto
                    m.localizedDescription = "Veya"
                    m.isEnabled = true
                    try await m.saveToPreferences()
                    try await m.loadFromPreferences()
                }
                bind(m)
                guard let connection = m.connection as? NETunnelProviderSession else {throw ProfileIssue.denied}
                if !idle { return }
                try connection.startTunnel(options: ["profile": node.value as NSString])
                expected = true
                status = .connecting
                // The extension runs without the UI. There is no periodic app timer.
                Task {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    self.sync()
                }
            } catch {
                expected = false
                sync()
                issue = ProfileIssue.denied.localizedDescription
            }
        }
    }

    func fetch(_ source: String) {
        guard editable else {return}
        busy = true
        Task {
            defer {busy = false}
            do {preview = try await Importer.load(source)}
            catch {issue = (error as? ProfileIssue ?? .invalid).localizedDescription}
        }
    }
    func accept(_ result: ImportResult) {
        var updated = profiles
        if let url = result.subscription {
            updated.nodes.removeAll { $0.fromSubscription }
            updated.subscription = url
        }
        var known = Set(updated.nodes.map(\.identity))
        for n in result.nodes where known.insert(n.identity).inserted {updated.nodes.append(n)}
        if updated.nodes.count > 500 {issue = ProfileIssue.tooLarge.localizedDescription;return}
        if !updated.nodes.contains(where: {$0.fromSubscription}) {updated.subscription = nil}
        if let old = profiles.current?.identity,
           let match = updated.nodes.first(where: {$0.identity == old}) {
            updated.selected = match.id
        } else {updated.selected = updated.nodes.first?.id}
        persist(updated)
    }
    func select(_ node: Node) {
        var updated = profiles
        updated.selected = node.id
        persist(updated)
    }
    func remove(_ id: UUID) {
        var updated = profiles
        updated.nodes.removeAll { $0.id == id }
        if updated.selected == id {updated.selected = updated.nodes.first?.id}
        if !updated.nodes.contains(where: {$0.fromSubscription}) {updated.subscription = nil}
        persist(updated)
    }
    func clear() {persist(ProfileList())}
    private func persist(_ updated: ProfileList) {
        guard editable else {return}
        busy = true
        Task {
            defer {busy = false}
            do {
                try await Vault.write(updated)
                profiles = updated
            } catch {issue = ProfileIssue.save.localizedDescription}
        }
    }
}
