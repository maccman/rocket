import Foundation

package struct InboxOverview: Equatable {
    package private(set) var unread = 0
    package private(set) var badgeUnread = 0
    package private(set) var priorityUnread = 0
    package private(set) var newslettersUnread = 0
    package private(set) var updatesUnread = 0
    package private(set) var promotionsUnread = 0

    package init(inbox: Inbox, index: ConversationIndex, now: Date = .now) {
        let focus = InboxFocus(inbox)
        for item in inbox.items where item.unread && item.historyOnly != true && inbox.isVisible(item, index: index) {
            if item.isNotification && inbox.preferences.showAgentNotifications == false { continue }
            count(item, by: 1, focus: focus, now: now)
        }
    }

    /// Both versions must be visible roots under the same sample policy and links.
    package mutating func replace(_ old: Item, with item: Item, focus: InboxFocus, now: Date) {
        if old.unread && old.historyOnly != true { count(old, by: -1, focus: focus, now: now) }
        if item.unread && item.historyOnly != true { count(item, by: 1, focus: focus, now: now) }
    }

    private mutating func count(_ item: Item, by delta: Int, focus: InboxFocus, now: Date) {
        if item.inInbox {
            unread += delta
            if focus.includes(item, at: now) {
                priorityUnread += delta
                if !item.sample { badgeUnread += delta }
            }
        }
        switch item.mailKind {
        case .newsletter: newslettersUnread += delta
        case .update: updatesUnread += delta
        case .promotion: promotionsUnread += delta
        case .other, .outreach: break
        }
    }
}
