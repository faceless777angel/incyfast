import Foundation
import NetworkExtension
import Combine

@MainActor
final class Session: ObservableObject {
    @Published private(set) var profiles = ProfileList()
    @Published var busy = true
    @Published private(set) var available = false
    @Published var status: NEVPNStatus = .invalid
    @Published var issue: String?
    @Published var preview: ImportResult?
    @Published private(set) var refreshing = false
    @Published private(set) var refreshNote: String?
    @Published private(set) var refreshFailed = false
    @Published var automatic = UserDefaults.standard.bool(forKey:"veya.automatic") {
        didSet {UserDefaults.standard.set(automatic, forKey:"veya.automatic")}
    }
    @Published var latencies: [UUID:Int] = [:]
    @Published var coverage: String?
    @Published var configured = false
    @Published var measuring = false
    @Published var runningNode: Node?
    var connectionTask: Task<Void,Never>?
    private var lastAttempt: Date?
    var manager: NETunnelProviderManager?
    private var observer: AnyCancellable?
    var expected = false
    var providerID: String { (Bundle.main.bundleIdentifier ?? "app.veya.mobile") + ".Tunnel" }

    var idle: Bool {status == .disconnected || status == .invalid}
    var editable: Bool {available && idle && !busy && !refreshing}
    var canRefresh: Bool {
        available && !busy && !refreshing && preview == nil && profiles.subscription != nil
    }
    var checkedLabel: String {
        guard let date = profiles.lastChecked else {return "Пока нет проверок"}
        return date.formatted(date: .abbreviated, time: .shortened)
    }
    var active: Bool {status == .connected || status == .reasserting}
    var top: String {
        if measuring {return "Выбираю сервер…"}
        switch status {
        case .connected: return "Туннель включён"
        case .connecting: return "Подключение…"
        case .disconnecting: return "Отключение…"
        case .reasserting: return "Восстанавливаем связь…"
        default: return busy ? "Подготовка…" : "Отключено"
        }
    }
    func bind(_ m: NETunnelProviderManager) {
        manager = m
        configured = m.isEnabled
        status = m.connection.status
        observer = NotificationCenter.default.publisher(for: .NEVPNStatusDidChange, object: m.connection)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.sync() }
            }
    }
    func sync() {
        guard let connection = manager?.connection else { return }
        status = connection.status
        if idle {runningNode = nil}
        if idle && expected && !busy {
            expected = false
            connection.fetchLastDisconnectError { [weak self] error in
                Task { @MainActor in
                    guard let self, self.idle, !self.expected else {return}
                    self.issue = error.map { Self.diagnostic($0, .exit) } ?? "Туннель закрылся. Попробуй другой сервер."
                }
            }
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
    func existing() async throws -> NETunnelProviderManager? {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        return managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID }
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
    func checkOnOpen(hours: Int) {
        if ProfileList.due(hours: hours, checked: profiles.lastChecked, attempt: lastAttempt, now: Date()) {
            refresh()
        }
    }

    // One writer at a time. Refresh never calls the VPN start or stop routines.
    func refresh() {
        guard canRefresh else {return}
        let snapshot = profiles
        lastAttempt = Date()
        refreshing = true
        refreshNote = nil
        refreshFailed = false
        Task {
            defer {refreshing = false}
            do {
                let report = try await Importer.refresh(snapshot)
                do {try await Vault.write(report.list)}
                catch {throw ProfileIssue.save}
                if report.changed {latencies = [:];coverage = nil}
                profiles = report.list
                refreshNote = report.message
            } catch {
                refreshFailed = true
                refreshNote = (error as? ProfileIssue ?? .fetch).localizedDescription
            }
        }
    }
    func accept(_ result: ImportResult) {
        do {
            let update = try profiles.merging(result, now: Date())
            persist(update.list, resetRefresh: result.subscription != nil)
        } catch {issue = (error as? ProfileIssue ?? .invalid).localizedDescription}
    }
    func select(_ node: Node) {
        automatic = false
        var updated = profiles
        updated.selected = node.id
        persist(updated)
    }
    func remove(_ id: UUID) {
        var updated = profiles
        updated.nodes.removeAll { $0.id == id }
        if updated.selected == id {updated.selected = updated.nodes.first?.id}
        updated.etag = nil
        updated.modified = nil
        if updated.nodes.isEmpty {updated.clearSource()}
        persist(updated, resetRefresh: true)
    }
    func forgetSubscription() {
        var copy = profiles
        copy.clearSource()
        copy.nodes.removeAll { $0.fromSubscription }
        copy.selected = copy.current?.id
        persist(copy, resetRefresh: true)
    }
    func clear() {persist(ProfileList(), resetRefresh: true)}
    private func persist(_ updated: ProfileList, resetRefresh: Bool = false) {
        guard editable else {return}
        busy = true
        Task {
            defer {busy = false}
            do {
                try await Vault.write(updated)
                profiles = updated
                if resetRefresh {
                    latencies = [:]
                    coverage = nil
                    refreshNote = nil
                    refreshFailed = false
                    lastAttempt = nil
                }
            } catch {issue = ProfileIssue.save.localizedDescription}
        }
    }
}
