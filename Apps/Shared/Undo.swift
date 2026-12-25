import Foundation
import RocketCore

/// One user action. Capture only the values needed to restore it, never the model or a whole inbox.
struct Reversal: Identifiable {
    let id = UUID()
    let route: Route
    let selection: String?
    var sample = false
    var priorityID: String?
    var gmailChanges: [GmailChange] = []
    let restore: @MainActor (Model) -> Bool
}

extension Model {
    func forgetUndo(where matches: (Reversal) -> Bool) {
        undoHistory.removeAll(where: matches)
        if let reversal, matches(reversal) {
            dismissNotice()
        }
    }

    func undo() {
        // A send has a short deadline and must never become a replayable history entry.
        if let pendingSend {
            undoSend(pendingSend.id)
            return
        }
        guard let previous = undoHistory.popLast() else { return }
        dismissNotice()
        guard previous.restore(self) else { return }
        for change in previous.gmailChanges { queueGmailChange(change) }
        route = previous.route
        selection = previous.selection
    }

    func syncChanges(_ changes: [GmailChange], undo: inout Reversal) {
        undo.gmailChanges = changes.map(\.reversed)
        for change in changes { queueGmailChange(change) }
    }

    /// Capture only the fields this action changed. A team reply, snooze wake or agent
    /// can change the same revision in the background, so check each value before restoring.
    func undoableEdit<each Value: Equatable & Sendable>(
        _ item: Item, removingRule: UUID? = nil, fields: repeat (WritableKeyPath<Item, each Value> & Sendable),
        change: (inout Item) -> Void
    ) -> Reversal {
        var updated = item
        change(&updated)
        var restores: [@Sendable (inout Item) -> Bool] = []
        func record<T: Equatable & Sendable>(_ field: WritableKeyPath<Item, T> & Sendable) {
            let before = item[keyPath: field]
            let after = updated[keyPath: field]
            guard before != after else { return }
            restores.append { target in
                guard target[keyPath: field] == after else { return false }
                target[keyPath: field] = before
                return true
            }
        }
        repeat record(each fields)
        let id = item.id
        let revision = item.revision
        edit(id) { $0 = updated }
        return Reversal(route: route, selection: id, sample: item.sample) { model in
            if let removingRule { model.db.rules.removeAll { $0.id == removingRule } }
            guard var current = model.visibleItem(id), current.revision == revision,
                restores.allSatisfy({ $0(&current) })
            else {
                model.notify("This conversation changed. Review the latest message.")
                return false
            }
            model.edit(id) { $0 = current }
            return true
        }
    }

    func change<Value: Equatable & Sendable>(
        _ item: Item, _ field: WritableKeyPath<Item, Value> & Sendable, to value: Value, notice: String
    ) {
        guard let current = visibleItem(item.id), current.revision == item.revision,
            current[keyPath: field] == item[keyPath: field], value != current[keyPath: field]
        else { return }
        let undo = undoableEdit(current, fields: field) { $0[keyPath: field] = value }
        notify(notice, undo: undo)
    }

    func addRule(_ rule: Rule) {
        db.rules.append(rule)
        let id = rule.id
        let undo = Reversal(route: route, selection: selection) { model in
            model.db.rules.removeAll { $0.id == id }
            return true
        }
        notify("Rule saved for future threads", undo: undo)
    }

    func updatePeople(_ people: [Identity], teammates: Set<String>?, notice: String) throws {
        guard writable else { throw Problem("The inbox is unavailable.") }
        guard db.directory != people || db.teammates != teammates else { return }
        let previous = db.directory
        let members = db.teammates
        let undo = Reversal(route: route, selection: selection) { model in
            guard model.db.directory == people, model.db.teammates == teammates else {
                model.notify("Contacts changed. Review People before editing.")
                return false
            }
            model.db.directory = previous
            model.db.teammates = members
            model.save()
            return true
        }
        try persistChanges { inbox in
            inbox.directory = people
            inbox.teammates = teammates
        }
        notify(notice, undo: undo)
    }

    func discardReply(_ item: Item) {
        guard let current = visibleItem(item.id), current.revision == item.revision,
            current.draft == item.draft, !current.draft.isEmpty
        else { return }
        let undo = undoableEdit(current, fields: \.draft, \.draftedBy) {
            $0.draft = ""
            $0.draftedBy = nil
        }
        notify("Reply discarded", undo: undo)
    }
}
