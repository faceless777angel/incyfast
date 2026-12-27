import Foundation

struct RefreshResult {
    let list: ProfileList
    let added: Int
    let removed: Int
    let changed: Bool
    let lostSelection: Bool
    let skipped: Int

    var message: String {
        var text: String
        if added > 0 || removed > 0 {
            text = "Добавлено \(added) · удалено \(removed)"
        } else {
            text = changed ? "Список обновлён" : "Без изменений"
        }
        if skipped > 0 { text += " · пропущено \(skipped)" }
        if lostSelection { text += ". Прежнего сервера нет в списке. Проверь выбор перед подключением." }
        return text
    }
}

extension ProfileList {
    static func due(hours: Int, checked: Date?, attempt: Date?, now: Date) -> Bool {
        guard hours > 0 else { return false }
        if let attempt, attempt <= now, now.timeIntervalSince(attempt) < 900 { return false }
        guard let checked, checked <= now else { return true }
        return now.timeIntervalSince(checked) >= Double(hours) * 3600
    }

    mutating func clearSource() {
        subscription = nil
        lastChecked = nil
        etag = nil
        modified = nil
    }

    // Only the subscription is replaced. A stable identity ignores a link's
    // display fragment. Manual nodes take precedence over identical imports.
    func merging(_ input: ImportResult, now: Date) throws -> RefreshResult {
        guard !input.nodes.isEmpty else { throw ProfileIssue.empty }
        var copy = self
        let replacing = input.subscription != nil
        let old = nodes.filter(\.fromSubscription)
        let retained = replacing ? nodes.filter { !$0.fromSubscription } : nodes
        var seen = Set(retained.map(\.identity))
        var previous = [String:UUID]()
        for n in old {previous[n.identity] = n.id}
        var fresh = [Node]()
        var skipped = input.skipped
        for var n in input.nodes {
            let key = n.identity
            guard seen.insert(key).inserted else { skipped += 1;continue }
            guard retained.count + fresh.count < 500 else {throw ProfileIssue.tooLarge}
            n.fromSubscription = replacing
            if replacing, let id = previous[key] {n.id = id}
            fresh.append(n)
        }
        if replacing {
            copy.subscription = input.subscription
            copy.lastChecked = now
            copy.etag = input.etag
            copy.modified = input.modified
        }
        copy.nodes = replacing ? fresh + retained : retained + fresh
        let before = current
        let match = before.flatMap { old in copy.nodes.first { $0.id == old.id } }
        let lost = before != nil && match == nil
        // Never start the replacement automatically or match a credential by label.
        copy.selected = match?.id ?? fresh.first?.id ?? copy.nodes.first?.id
        let oldIDs = Set(nodes.map(\.id)), newIDs = Set(copy.nodes.map(\.id))
        return RefreshResult(list:copy, added:newIDs.subtracting(oldIDs).count,
                             removed:oldIDs.subtracting(newIDs).count,
                             changed:copy.nodes != nodes, lostSelection:lost, skipped:skipped)
    }
}
