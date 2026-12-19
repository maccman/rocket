import Foundation
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func contactDirectoryGroupsAndSelectsMatchingHandles() throws {
    var db = Inbox()
    let book = ContactBook()
    #expect(book.directory(in: db).selected == nil)
    let teammate = Identity(name: "Maya Chen", handle: "maya", email: "maya@studio.example")
    let group = Identity(name: "Design", handle: "design", email: teammate.email, kind: .group)
    let agent = Identity(name: "Scout", handle: "scout", email: "scout@studio.example", kind: .agent)
    db.directory = [group, teammate, agent]
    db.teammates = [teammate.email, agent.email]
    let directory = book.directory(in: db)
    #expect(directory.team == [teammate, agent])
    #expect(directory.others == [group])
    #expect(directory.selected == teammate)
    book.reveal(group, in: db)
    #expect(book.directory(in: db).selected == group)
    for term in ["@SCOUT", " agent ", agent.email] {
        book.query = term
        #expect(book.directory(in: db).selected == agent)
    }
    book.query = "not here"
    #expect(book.directory(in: db).selected == nil)
    book.query = ""
    #expect(book.directory(in: db).selected == group)
    db.directory = [agent]
    #expect(book.directory(in: db).selected == agent)
}

@Test @MainActor func savedContactFollowsARenamedHandleAndTeamChange() throws {
    var db = Inbox()
    let original = Identity(name: "Maya Chen", handle: "maya", email: "maya@studio.example")
    db.directory = [original]
    let book = ContactBook()
    book.query = "@maya"
    book.teamExpanded = false
    var edited = original
    edited.handle = "@Design"
    let change = try db.savingContact(edited, replacing: original, onTeam: true)
    db.directory = change.people
    db.teammates = change.teammates
    book.reveal(change.contact, in: db)
    #expect(book.query.isEmpty && book.teamExpanded && book.handle == "design")
    #expect(book.directory(in: db).selected == change.contact)
}

@Test @MainActor func conversationAndComposerReturnToTheSelectedContact() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.db.directory = Samples.members
        let contact = try #require(model.db.people.last)
        model.showMailboxPage(.people)
        model.contactBook.reveal(contact, in: model.db)
        model.open(item.id)
        #expect(model.item?.id == item.id && model.showingContacts)
        model.back()
        #expect(model.route.page == .people && model.item == nil)
        model.compose(address: contact.email)
        let draft = try #require(model.newMessage)
        #expect(draft.to == contact.email && !model.showingContacts)
        model.closeNewMessage(draft.id)
        #expect(model.showingContacts && model.contactBook.directory(in: model.db).selected == contact)
    }
}

@Test @MainActor func contactBookFitsNarrowAndWidePanes() async {
    _ = NSApplication.shared
    await withInbox { model in
        model.showMailboxPage(.people)
        let contact = Identity(
            name: String(repeating: "Long department name ", count: 5), handle: String(repeating: "x", count: 48),
            email: String(repeating: "user", count: 14) + "@organization.example", kind: .role)
        for people in [[], [contact]] {
            model.db.directory = people
            for scheme in [ColorScheme.light, .dark] {
                let profile = NSHostingController(
                    rootView: ContactProfile(m: model).environment(model.photos).environment(\.colorScheme, scheme))
                for width in [CGFloat(460), 840] {
                    let proposal = CGSize(width: width, height: 560)
                    let size = profile.sizeThatFits(in: proposal)
                    #expect(size.width <= width && size.height <= proposal.height)
                }
            }
        }
    }
}
