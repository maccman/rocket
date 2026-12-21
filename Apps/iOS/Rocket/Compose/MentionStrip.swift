import RocketCore
import SwiftUI

/// Only selecting a suggestion edits the envelope. Pasting a handle leaves it as text.
struct MentionStrip: View {
    let m: Model
    let account: String
    let text: String
    let selection: TextSelection?
    let visible: [String]
    let hidden: [String]
    var thread: Conversation?
    var teamOnly = false
    var senderOnly = false
    let complete: (MentionCompletion) -> Void

    private var query: MentionQuery? {
        guard text.contains("@"), let selection, case .selection(let range) = selection.indices,
            range.isEmpty, range.lowerBound >= text.startIndex, range.upperBound <= text.endIndex
        else { return nil }
        return MentionQuery(text, selection: NSRange(range, in: text))
    }

    private func matches(_ query: MentionQuery) -> [Mention] {
        let sample = thread?.item.sample ?? (m.db.mailboxes.isEmpty && m.db.preferences.showSample)
        let team = thread?.members ?? (sample ? Samples.members : m.db.team)
        let people = sample ? Samples.members : m.db.people
        let results = Mention.matches(
            query.query, account: account, recipients: visible,
            posts: teamOnly ? [] : thread?.posts ?? [],
            recent: teamOnly || sample ? [] : m.recentContacts(from: account),
            people: teamOnly ? team : people,
            contacts: teamOnly || sample ? [] : m.photos.google[account]?.contacts ?? [], team: team)
        return results.filter { person in
            if teamOnly { return person.team }
            if hidden.contains(person.email) { return false }
            if senderOnly || (thread != nil && person.team) { return visible.contains(person.email) }
            return true
        }
    }

    var body: some View {
        if let query {
            let people = matches(query)
            if !people.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(people) { person in
                            Button {
                                complete(query.completing(person))
                            } label: {
                                HStack(spacing: 8) {
                                    ContactAvatar(name: person.name, email: person.email, agent: person.agent, size: 30)
                                    VStack(alignment: .leading) {
                                        Text(
                                            visible.contains(person.email)
                                                ? "@\(person.handle)" : "Add @\(person.handle)"
                                        )
                                        .font(.subheadline.weight(.semibold))
                                        Text(verbatim: person.email).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.padding(.horizontal, 11).padding(.vertical, 7)
                                    .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 15))
                            }.buttonStyle(.plain).accessibilityIdentifier("mention-\(person.email)")
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}
