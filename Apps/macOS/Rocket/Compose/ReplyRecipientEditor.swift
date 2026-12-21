import RocketCore
import SwiftUI

extension ReplyField {
    var shortcut: Shortcut {
        switch self {
        case .to: .focusTo
        case .cc: .focusCc
        case .bcc: .focusBcc
        }
    }

    var tint: Color { self == .bcc ? .paired(0x6754B6, 0xC9B6FF) : .letterBlue }
}

private struct RecipientDrag {
    let email: String
    let location: CGPoint
}

private struct RecipientChange {
    let before: ConversationRecipients
    let after: ConversationRecipients
    let inferredTeam: Bool
}

/// One instance per audience. Completed chips belong to the draft, while searches,
/// selection and undo stay with this composer and never become outgoing headers.
struct ReplyRecipientEditor<Leading: View, Trailing: View>: View {
    let draft: InlineReply
    let list: ConversationRecipients
    let writing: Bool
    let review: () -> Void
    let focusBody: () -> Void
    let select: (Audience) -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    @State private var field: ReplyField = .to
    @State private var input = ""
    @State private var inspecting: String?
    @State private var highlighted: String?
    @State private var showRecent = false
    @State private var issue: String?
    @State private var history: [Connection: RecipientHistory] = [:]
    @State private var changes: [RecipientChange] = []
    @FocusState private var focused: ReplyField?
    @State private var enteredField = false
    @State private var tabTarget: ReplyField?
    @Namespace private var editorSpace
    @State private var rowFrames: [ReplyField: CGRect] = [:]
    @GestureState private var drag: RecipientDrag?

    private var m: Model { draft.model }
    private var c: Conversation { draft.conversation }
    private var mode: Audience { draft.mode }
    private var team: Bool { mode == .team }
    private var expanded: Bool { m.recipientReview?.id == mode }
    private var editable: Bool { draft.outgoing == nil && !draft.pending }
    private var previous: RecipientChange? { changes.last?.after == list ? changes.last : nil }
    private var dirty: Bool { inspecting.map { input != $0 } ?? !input.trimmed.isEmpty }
    private var people: [Identity] { c.item.sample ? Samples.members : m.db.people }
    private var mailboxes: [Mailbox] {
        guard expanded, !team, !c.item.sample, let box = m.db.mailbox(for: c.account) else { return [] }
        return [box] + m.db.mailboxes.filter { $0.id != box.id }
    }

    private var ink: Color { .paired(0x222328, 0xF1F1F5) }
    private var muted: Color { .paired(0x656971, 0xBCBEC7) }
    private var rule: some View { Rectangle().fill(muted.opacity(0.24)).frame(height: 0.5) }

    private func contactName(_ email: String) -> String {
        c.members.first { $0.email == email }?.name
            ?? m.toName(for: email, account: c.account, thread: c.item)
            ?? (c.item.sample ? c.item.posts.last { $0.mail?.from == email }?.author : nil) ?? email
    }

    // Resolve each address once even for a long Cc list. A shared name is not enough to distinguish people.
    private var names: [String: String] {
        let groups = Dictionary(grouping: Set(list.fields.all), by: contactName)
        var result: [String: String] = [:]
        for (name, emails) in groups where emails.count == 1 { result[emails[0]] = name }
        return result
    }

    private var search: RecipientSearch? {
        guard expanded, !team, inspecting == nil, showRecent || !input.trimmed.isEmpty else { return nil }
        let boxes = mailboxes
        return RecipientSearch(
            input, people: people, contacts: c.item.sample ? [] : m.photos.google[c.account]?.contacts ?? [],
            history: boxes.first.flatMap { history[$0.id] } ?? .init(),
            otherField: (list.fields.all + [c.account]).joined(separator: ", "),
            otherHistories: boxes.dropFirst().compactMap { history[$0.id] })
    }

    var body: some View {
        let labels = names
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                leading().disabled(dirty)
                HStack(spacing: 5) {
                    if !expanded { summary(labels) }
                    if !team, let from = m.db.mailboxAddress(for: c.item) {
                        Text(verbatim: "From " + from).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).help(from).layoutPriority(-1)
                    }
                    Spacer(minLength: 0)
                    if previous != nil && !draft.changed {
                        Button("Undo recipient change", systemImage: "arrow.uturn.backward", action: undo)
                            .labelStyle(.iconOnly).help("Undo recipient change  ⌘Z").disabled(dirty)
                    }
                    if expanded, case .customer = mode, !draft.changed {
                        Button(list.senderOnly ? (previous == nil ? "Reply all" : "Restore group") : "Sender only") {
                            toggleSender()
                        }.disabled(dirty).fixedSize()
                    }
                    Button {
                        if expanded { finish() } else { open(.to) }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold)).frame(width: 23, height: 23)
                            .background(.primary.opacity(0.05), in: .circle)
                    }
                    .accessibilityLabel(expanded ? "Collapse recipients" : "Edit recipients")
                    .help(expanded ? "Return to message  Esc" : "Edit recipients  A")
                }
                .font(.callout.weight(.medium)).foregroundStyle(
                    team ? Color.paired(0x157143, 0x72DB9E) : Color.letterBlue
                )
                .buttonStyle(.plain).disabled(!editable)
                trailing()
            }
            if expanded {
                rule
                if draft.changed { changed }
                if team {
                    teammates
                } else {
                    let results = search
                    ForEach(ReplyField.allCases, id: \.self) { row in
                        address(row, labels: labels)
                        if row == field, let results { suggestions(results) }
                        if row != .bcc { rule }
                    }
                    if list.to.isEmpty { Text("Add a To recipient before sending.").foregroundStyle(.secondary) }
                }
                if let issue {
                    Text(issue).foregroundStyle(Color.discussionInk).fixedSize(horizontal: false, vertical: true)
                }
                rule
            }
        }
        .font(.callout).foregroundStyle(ink)
        .coordinateSpace(name: editorSpace)
        .overlay(alignment: .topLeading) {
            if let drag {
                Text(verbatim: labels[drag.email] ?? drag.email).font(.callout.weight(.medium))
                    .lineLimit(1).padding(.horizontal, 10).frame(height: 28)
                    .background(.regularMaterial, in: .capsule).shadow(color: .black.opacity(0.15), radius: 4)
                    .offset(x: drag.location.x + 6, y: drag.location.y - 14)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .background { InboxKeyMonitor(handle: key) }
        // The split view can briefly return focus to the message as a row mounts.
        // Request the active field after layout, even on a rapid Escape and reopen.
        .task(id: expanded && !team && inspecting == nil ? field : nil) {
            guard expanded, !team, inspecting == nil else { return }
            await Task.yield()
            if !Task.isCancelled && expanded { focused = field }
        }
        .onChange(of: expanded, initial: true) { _, open in
            if !open {
                enteredField = false
                clear()
            }
        }
        .onChange(of: focused) { _, row in
            guard let row else { return }
            enteredField = true
            if row == tabTarget { tabTarget = nil }
        }
        .onChange(of: writing) { _, active in
            if active && expanded && (team || enteredField) && commit() { m.recipientReview = nil }
        }
        .onChange(of: draft.outgoing?.message.id) { changes.removeAll() }
        .task(id: mailboxes.map(\.id)) {
            let db = m.db
            for mailbox in mailboxes where history[mailbox.id] == nil {
                let snapshot = await db.recipientHistory(for: mailbox)
                if Task.isCancelled { return }
                history[mailbox.id] = snapshot
            }
        }
    }

    @ViewBuilder private func summary(_ labels: [String: String]) -> some View {
        Button {
            open(.to)
        } label: {
            HStack(spacing: 4) {
                if team { Image(systemName: "lock.fill").font(.caption) }
                let names = list.to.map { labels[$0] ?? $0 }.joined(separator: ", ")
                Text(
                    verbatim: team
                        ? (names.isEmpty ? "Select teammates" : names) : "To " + (names.isEmpty ? "…" : names)
                )
                .lineLimit(1).truncationMode(.middle)
            }.frame(height: 25).contentShape(.rect)
        }.help(list.to.joined(separator: ", ") + (team ? "" : "  " + Shortcut.focusTo.label))
        if !team {
            ForEach([ReplyField.cc, .bcc], id: \.self) { row in
                let emails = list.fields[row]
                Button {
                    open(row)
                } label: {
                    HStack(spacing: 4) {
                        if row == .bcc { Image(systemName: "lock").font(.caption) }
                        Text(row.rawValue + (emails.isEmpty ? "" : " \(emails.count)"))
                    }
                    .padding(.horizontal, 7).frame(height: 24)
                    .background(row.tint.opacity(0.09), in: .rect(cornerRadius: 7)).foregroundStyle(row.tint)
                }.fixedSize().help("Edit \(row.rawValue)  \(row.shortcut.label)\n" + emails.joined(separator: ", "))
            }
        }
    }

    private var changed: some View {
        HStack {
            Text("Recipients changed. Check the addresses before sending.").foregroundStyle(Color.discussionInk)
            if let current = c.recipients(for: mode, senderOnly: list.senderOnly) {
                Button("Use current list") { apply(current) }
            }
            if !team, list.original != nil {
                Button("Keep edits") { edit(list.fields) }
            }
        }.buttonStyle(.link).disabled(dirty)
    }

    private var teammates: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Conversation team", systemImage: "lock.fill").fontWeight(.medium)
                Spacer()
                if !c.item.sample {
                    Button("People…") {
                        m.recipientReview = nil
                        m.navigate(Route(page: .people))
                    }.buttonStyle(.link)
                }
            }
            ScrollView {
                AddressLayout(includesEditor: false) {
                    ForEach(c.members) { person in
                        let duplicate = c.members.contains { $0.email != person.email && $0.name == person.name }
                        let selected = list.to.contains(person.email)
                        Button {
                            var review = ReplyRecipientReview(in: c, for: .team)
                            review.include(person.email, !selected)
                            if let next = review.preview(in: c).proposed { apply(next) }
                        } label: {
                            HStack(spacing: 5) {
                                ContactAvatar(
                                    name: person.name, email: person.email, agent: person.kind == .agent, size: 21)
                                Text(verbatim: duplicate ? person.email : person.name).lineLimit(1).truncationMode(
                                    .middle)
                                Image(systemName: selected ? "checkmark" : "plus")
                            }.padding(.leading, 4).padding(.trailing, 9).frame(height: 29)
                                .background(
                                    selected ? Color.green.opacity(0.12) : Color.primary.opacity(0.05), in: .capsule)
                        }.buttonStyle(.plain).foregroundStyle(ink).help(person.email).accessibilityValue(
                            selected ? "Included" : "Excluded")
                    }
                }
            }.frame(maxHeight: 102).fixedSize(horizontal: false, vertical: true)
            Text("Selected teammates receive team posts and default copies of replies. Private copies stay on Bcc.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func address(_ row: ReplyField, labels: [String: String]) -> some View {
        let emails = list.fields[row]
        let active = row == field
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Button {
                    open(row)
                } label: {
                    HStack(spacing: 3) {
                        Text(row.rawValue)
                        if row == .bcc { Image(systemName: "lock").font(.caption) }
                    }.frame(width: 42, height: 30, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain).foregroundStyle(row == .bcc || focused == row ? row.tint : muted)
                    .help("Focus \(row.rawValue)  \(row.shortcut.label)\nTab or Shift-Tab to change fields")
                ScrollViewReader { proxy in
                    ScrollView {
                        AddressLayout(includesEditor: active && inspecting == nil) {
                            ForEach(emails, id: \.self) { email in chip(email, title: labels[email] ?? email, row: row)
                            }
                            if active && inspecting == nil {
                                TextField(placeholder(row), text: binding).textFieldStyle(.plain)
                                    .focused($focused, equals: row).accessibilityLabel(row.rawValue)
                                    .frame(height: 30).id(row)
                            } else if emails.isEmpty {
                                Button(placeholder(row)) { open(row) }.buttonStyle(.plain).foregroundStyle(muted)
                                    .lineLimit(1).frame(height: 30)
                            }
                        }
                    }
                    .background {
                        Color.clear.contentShape(.rect).onTapGesture { open(row) }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 102).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: emails) { if active { proxy.scrollTo(row, anchor: .bottom) } }
                    .onChange(of: focused) { if focused == row { proxy.scrollTo(row, anchor: .bottom) } }
                }
                Button {
                    open(row, recent: true)
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 15)).frame(width: 24, height: 30)
                }.buttonStyle(.plain).foregroundStyle(row.tint).accessibilityLabel("Add \(row.rawValue) recipient")
            }
            .contentShape(.rect)
            .onGeometryChange(for: CGRect.self) { [editorSpace] in
                $0.frame(in: .named(editorSpace))
            } action: {
                rowFrames[row] = $0
            }
            .background {
                if let drag, !emails.contains(drag.email), destination(at: drag.location) == row {
                    RoundedRectangle(cornerRadius: 7).fill(row.tint.opacity(0.12)).padding(-4)
                }
            }
            if active, let inspecting { inspector(inspecting) }
        }
    }

    private func destination(at point: CGPoint) -> ReplyField? {
        ReplyField.allCases.first { rowFrames[$0]?.insetBy(dx: -4, dy: -6).contains(point) == true }
    }

    private func placeholder(_ row: ReplyField) -> String {
        if !list.fields[row].isEmpty { return "" }
        return row == .bcc ? "Type a name or drag someone here" : "Name, email or @handle"
    }

    private func chip(_ email: String, title: String, row: ReplyField) -> some View {
        let selected = inspecting == email
        return HStack(spacing: 2) {
            Button {
                guard !dirty else { return }
                if selected {
                    open(row)
                    return
                }
                clear()
                field = row
                inspecting = email
                input = email
                focused = nil
            } label: {
                HStack(spacing: 5) {
                    ContactAvatar(name: title, email: email, size: 20)
                    Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                }.padding(.leading, 4).frame(height: 28)
            }.accessibilityLabel("Edit \(email)")
                .highPriorityGesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .named(editorSpace))
                        .updating($drag) { value, state, _ in
                            if !dirty { state = RecipientDrag(email: email, location: value.location) }
                        }
                        .onEnded { value in
                            guard let target = destination(at: value.location) else { return }
                            move(email, to: target)
                        })
            Button {
                remove(email)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : muted)
                    .frame(width: 21, height: 26).contentShape(.rect)
            }.accessibilityLabel("Remove \(email)").disabled(dirty)
        }
        .font(.system(size: 13, weight: .medium)).buttonStyle(.plain)
        .foregroundStyle(selected ? Color.white : row == .bcc ? row.tint : ink)
        .background(
            selected ? row.tint : row == .bcc ? row.tint.opacity(0.11) : Color.primary.opacity(0.055), in: .capsule
        )
        .help(email)
    }

    private func inspector(_ email: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil")
            TextField("Email address", text: binding).textFieldStyle(.plain).focused($focused, equals: field)
            if dirty {
                Button("Update") { _ = commit() }
                Button("Cancel") { clear() }
            } else {
                Text("Move to").foregroundStyle(.secondary)
                ForEach(ReplyField.allCases.filter { $0 != field }, id: \.self) { destination in
                    Button(destination.rawValue) { move(email, to: destination) }
                        .foregroundStyle(destination.tint)
                        .accessibilityLabel("Move \(email) to \(destination.rawValue)")
                }
            }
        }.buttonStyle(.borderless).controlSize(.small).padding(7).background(
            .primary.opacity(0.045), in: .rect(cornerRadius: 9))
    }

    private func suggestions(_ search: RecipientSearch) -> some View {
        VStack(spacing: 2) {
            ForEach(search.matches.prefix(3)) { match in
                Button {
                    _ = commit(search.completing(match))
                } label: {
                    HStack {
                        ContactAvatar(name: match.name, email: match.email, agent: match.kind == .agent, size: 24)
                        Text(verbatim: match.name).fontWeight(.medium)
                        if match.name != match.email { Text(verbatim: match.email).foregroundStyle(.secondary) }
                        Spacer()
                        if let other = match.otherAccount { Text("In \(other)").foregroundStyle(.secondary) }
                        if highlighted == match.id { Image(systemName: "return") }
                    }.lineLimit(1).truncationMode(.middle).padding(.horizontal, 8).frame(height: 32)
                }.buttonStyle(Hover(active: highlighted == match.id)).help(match.email)
            }
        }.padding(.leading, 46)
    }

    private var binding: Binding<String> {
        Binding(
            get: { input },
            set: { value in
                input = value
                issue = nil
                highlighted = nil
                showRecent = false
                m.recipientReview?.unfinished = dirty
                if inspecting == nil && (value.last == "," || value.last == ";" || value.contains(where: \.isNewline)) {
                    _ = commit()
                }
            })
    }

    private func clear() {
        tabTarget = nil
        input = ""
        inspecting = nil
        showRecent = false
        highlighted = nil
        issue = nil
        m.recipientReview?.unfinished = false
    }

    private func open(_ row: ReplyField, recent: Bool = false) {
        let refocus = expanded && field == row && inspecting == nil
        guard editable, !expanded || commit() else { return }
        field = row
        if !expanded { review() }
        showRecent = recent
        if !team && refocus { focused = row }
    }

    private func finish() {
        guard commit() else { return }
        m.recipientReview = nil
        focusBody()
    }

    private func commit(_ completion: String? = nil) -> Bool {
        guard dirty || completion != nil else {
            clear()
            return true
        }
        do {
            let emails = try ReplyFields.resolve(completion ?? input, people: people)
            guard !emails.isEmpty else { throw Problem("Enter an email address.") }
            var fields = list.fields
            try fields.add(emails, to: field, replacing: inspecting)
            return edit(fields)
        } catch {
            issue = error.localizedDescription
            focused = field
            return false
        }
    }

    private func remove(_ email: String) {
        if case .external = mode, list.original == nil, list.added == [email] {
            do {
                let next = try draft.remove(email)
                if next != mode { select(next) }
            } catch { issue = error.localizedDescription }
            return
        }
        var fields = list.fields
        fields.remove(email)
        edit(fields)
    }

    private func move(_ email: String, to row: ReplyField) {
        guard !dirty, list.fields.field(of: email) != row else { return }
        var fields = list.fields
        fields.move(email, to: row)
        if edit(fields) {
            field = row
            focused = row
        }
    }

    @discardableResult private func edit(_ fields: ReplyFields) -> Bool {
        do {
            let next = try c.editedReply(fields, for: mode)
            // A duplicate or a rejected move must not adopt a suggestion or pin a new envelope.
            if !draft.changed && next.fields == list.fields {
                clear()
            } else if !apply(next) {
                return false
            }
            if fields != next.fields {
                issue = "Private teammates stay on Bcc unless every outside recipient has seen their address."
            }
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }

    @discardableResult private func apply(_ next: ConversationRecipients, undoing change: RecipientChange? = nil)
        -> Bool
    {
        do {
            if list != next {
                try draft.address(next, inferTeam: change?.inferredTeam == true)
                if draft.changed {
                    changes.removeAll()
                } else if change == nil {
                    if previous == nil { changes.removeAll() }
                    changes.append(
                        RecipientChange(before: list, after: next, inferredTeam: team && c.item.teamTo == nil))
                    if changes.count > 30 { changes.removeFirst() }
                }
            }
            clear()
            if !team && expanded { focused = field }
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }

    private func undo() {
        guard let previous, !dirty, !draft.changed else { return }
        if apply(previous.before, undoing: previous) { changes.removeLast() }
    }

    private func toggleSender() {
        if list.senderOnly, previous != nil {
            undo()
            return
        }
        guard let next = c.recipients(for: mode, senderOnly: !list.senderOnly) else {
            issue = "Check the original email before changing recipients."
            return
        }
        apply(next)
    }

    private func key(_ event: NSEvent) -> Bool {
        guard let window = event.window, editable, m.item?.id == c.item.id, m.quickLookup == nil, m.composing == nil,
            m.messageDetailsID == nil, !m.showKeys, m.error == nil,
            (window.firstResponder as? NSTextView)?.hasMarkedText() != true
        else { return false }
        if let editor = window.firstResponder as? NSText, editor.isEditable, !writing, focused == nil {
            return false
        }
        if !team, let row = ReplyField.allCases.first(where: { $0.shortcut == event.rocketShortcut }) {
            if !event.isARepeat { open(row) }
            return true
        }
        guard expanded else { return false }
        if event.keyCode == 53, event.shortcutModifiers.isEmpty {
            if dirty || inspecting != nil || showRecent {
                clear()
                focused = field
            } else {
                finish()
            }
            return true
        }
        if event.rocketShortcut == .undo, !dirty, previous != nil {
            undo()
            return true
        }
        // SwiftUI removes the old field before the next one takes focus. A second Tab
        // in that gap belongs to this editor only while the window itself has focus.
        let betweenRows = event.keyCode == 48 && tabTarget == field && window.firstResponder === window
        guard !team, focused != nil || betweenRows, event.shortcutModifiers.subtracting(.shift).isEmpty else {
            return false
        }
        switch event.keyCode {
        case 48:
            guard commit() else { return true }
            let rows = ReplyField.allCases
            let index = (rows.firstIndex(of: field) ?? 0) + (event.shortcutModifiers.contains(.shift) ? -1 : 1)
            if rows.indices.contains(index) {
                field = rows[index]
                tabTarget = field
            } else {
                focused = nil
                m.recipientReview = nil
                focusBody()
            }
        case 125, 126:
            showRecent = true
            guard let options = search?.matches.prefix(3), !options.isEmpty else { return false }
            let index = options.firstIndex { $0.id == highlighted } ?? -1
            highlighted = options[min(options.count - 1, max(0, index + (event.keyCode == 125 ? 1 : -1)))].id
        case 36, 76:
            if !dirty && highlighted == nil {
                finish()
            } else if let search, let completed = search.submitting(highlighted: highlighted) {
                _ = commit(completed)
            } else if let first = search?.matches.first {
                highlighted = first.id
            } else {
                _ = commit()
            }
        case 51 where input.isEmpty && inspecting == nil:
            if !event.isARepeat, let email = list.fields[field].last { remove(email) }
        default: return false
        }
        return true
    }
}
