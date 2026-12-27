import Foundation
import NetworkExtension

extension Session {
    enum Phase: String {
        case inspection = "Чтение профилей VPN"
        case save = "Сохранение профиля VPN"
        case reload = "Проверка сохранённого профиля"
        case start = "Запуск VPN-расширения"
        case exit = "Остановка VPN-расширения"
    }

    static func diagnostic(_ error: Error, _ phase: Phase) -> String {
        let err = error as NSError
        let code = "\(err.domain) · \(err.code)"
        let hint: String
        switch phase {
        case .inspection, .save:
            hint = "Если появится системный запрос, нажми «Разрешить». Если запроса нет, проверь установку версии с правами Packet Tunnel."
        case .reload: hint = "Открой настройки VPN в iOS и проверь, есть ли профиль Veya."
        case .start, .exit: hint = "Проверь выбранный сервер и установку расширения Tunnel."
        }
        return "\(phase.rawValue)\n\(code)\n\(hint)"
    }

    func requestVPN(connect: Bool) {
        guard available, idle, !busy else {return}
        if connect && profiles.current == nil {return}
        busy = true
        connectionTask = Task { [weak self] in
            guard let self else {return}
            defer {
                self.measuring = false
                self.busy = false
                self.connectionTask = nil
            }
            var phase = Phase.inspection
            do {
                guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("Tunnel.appex"),
                      let plugin = Bundle(url:url), plugin.bundleIdentifier == self.providerID else {
                    self.issue = "В составе приложения не найдено расширение Tunnel. Установи полную сборку Veya."
                    return
                }
                // Read before changing a VPN configuration. Only touch our own provider.
                let saved = try await self.existing()
                let m = saved ?? NETunnelProviderManager()
                if saved != nil {
                    try await m.loadFromPreferences()
                }
                if saved == nil || !m.isEnabled || m.connection.status == .invalid {
                    let proto = NETunnelProviderProtocol()
                    proto.providerBundleIdentifier = self.providerID
                    proto.serverAddress = "Veya"
                    proto.providerConfiguration = ["version": 1]
                    proto.disconnectOnSleep = false
                    m.protocolConfiguration = proto
                    m.localizedDescription = "Veya"
                    m.isEnabled = true
                    phase = .save
                    try await m.saveToPreferences()
                    phase = .reload
                    try await m.loadFromPreferences()
                }
                self.bind(m)
                self.configured = m.isEnabled
                guard connect, self.idle, var node = self.profiles.current else {return}
                if self.automatic && self.profiles.nodes.count > 1 {
                    self.measuring = true
                    let candidates = self.profiles.nodes
                    let report = await LocationPicker.evaluate(candidates) { target in
                        await LocationPicker.measure(target)
                    }
                    self.measuring = false
                    guard !Task.isCancelled else {return}
                    self.latencies = report.milliseconds
                    self.coverage = report.checked < report.total ? "Проверено \(report.checked) из \(report.total)" : nil
                    guard let best = report.best else {
                        self.issue = "Нет ответов на проверку TCP. Выбери сервер вручную или повтори попытку."
                        return
                    }
                    node = best
                }
                guard !Task.isCancelled, self.idle else {return}
                phase = .start
                guard let connection = m.connection as? NETunnelProviderSession else {throw ProfileIssue.denied}
                try connection.startTunnel(options:["profile":node.value as NSString])
                self.runningNode = node
                self.expected = true
                self.status = .connecting
                Task {
                    try? await Task.sleep(nanoseconds:1_000_000_000)
                    self.sync()
                }
            } catch {
                self.expected = false
                if phase != .start {self.configured = false}
                self.sync()
                self.issue = Self.diagnostic(error, phase)
            }
        }
    }

    func toggle() {
        if measuring {connectionTask?.cancel();return}
        guard !busy else {return}
        if !idle {
            expected = false
            manager?.connection.stopVPNTunnel()
        } else {
            requestVPN(connect:true)
        }
    }
}
