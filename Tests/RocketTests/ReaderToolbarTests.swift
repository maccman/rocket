import AppKit
import SwiftUI
import Testing

@testable import Rocket
@testable import RocketCore

@Test @MainActor func firstSendTitleOutgrowsNewMessageLabel() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
        model.compose(address: "drew@example.org, kelly@example.org")
        var draft = try #require(model.newMessage)
        draft.text = "Can we meet next week to discuss the plans for the new studio?"
        draft.subject = draft.conversationSubject

        @MainActor func titleWidth(proposed width: CGFloat) -> CGFloat {
            let host = NSHostingController(rootView: ReaderTitle(m: model).environment(model.photos))
            return host.sizeThatFits(in: CGSize(width: width, height: 52)).width
        }

        let label = titleWidth(proposed: 800)
        try model.queueSend(draft, delay: .seconds(60)) { throw Problem("Offline fixture") }
        defer { model.cancelPendingSend() }
        model.previewSendID = draft.id
        model.composing = nil

        let preview = titleWidth(proposed: label)
        #expect(preview > label)
        #expect(preview == titleWidth(proposed: 800))
        #expect(preview <= 327)  // 315-point conversation title plus its leading inset.

        let notice = try #require(model.toolbarNotice)
        let badge = NSHostingController(rootView: NoticeBadge(model: model, notice: notice).fixedSize())
        let size = badge.sizeThatFits(in: CGSize(width: 800, height: 52))
        let toolbar = ReaderToolbar(model: model, compact: false)
        #expect(toolbar.fits(size.width, detailWidth: 820, titleWidth: preview))
        #expect(!toolbar.fits(size.width, detailWidth: 480, titleWidth: preview))
        #expect(size.width <= 448 && size.height <= 52)
    }
}

@Test @MainActor func confirmationsLeaveRoomForTheTitleAndReaderActions() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.open(item.id)
        let full = ReaderToolbar(model: model, compact: false)
        let compact = ReaderToolbar(model: model, compact: true)
        // The same detail width has less available space when the window
        // controls share the toolbar with the title in avatar mode.
        #expect(full.fits(268, detailWidth: 830, titleWidth: 209))
        #expect(full.fits(368, detailWidth: 830, titleWidth: 209))
        #expect(compact.fits(268, detailWidth: 830, titleWidth: 209))
        #expect(!compact.fits(368, detailWidth: 830, titleWidth: 209))
        #expect(!full.fits(268, detailWidth: 690, titleWidth: 327))
        #expect(!full.fits(560, detailWidth: 830, titleWidth: 209))
    }
}

@Test @MainActor func noticeHoverPreservesRemainingTimeAndIgnoresOldViews() async throws {
    try await withInbox { model in
        model.notify("Sync complete")
        let first = try #require(model.toolbarNotice)
        let deadline = try #require(model.noticeDeadline)
        model.setNoticePaused(true, id: first.id, now: deadline - .seconds(2))
        #expect(model.noticeDeadline == nil)
        model.setNoticePaused(true, id: first.id, now: deadline)
        model.setNoticePaused(false, id: first.id, now: deadline + .seconds(8))
        #expect(model.noticeDeadline == deadline + .seconds(10))

        model.notify("Sync complete")
        let next = try #require(model.toolbarNotice)
        #expect(next.id != first.id)
        let nextDeadline = try #require(model.noticeDeadline)
        model.setNoticePaused(true, id: first.id)
        #expect(model.noticeDeadline == nextDeadline)
        model.setNoticePaused(true, id: next.id)
        model.setNoticePaused(false, id: first.id)
        #expect(model.noticeDeadline == nil)
        model.dismissNotice()
        model.setNoticePaused(false, id: next.id)
        #expect(model.noticeDeadline == nil && model.toolbarNotice == nil)
    }
}

@Test @MainActor func dismissingAnArchiveConfirmationKeepsKeyboardUndo() async throws {
    try await withInbox { model in
        let item = try #require(model.rows.first)
        model.move(item, to: .closed)
        let archive = try #require(model.toolbarNotice)
        #expect(archive.symbol == "archivebox.fill" && archive.text == "Moved to Archive")
        #expect(archive.undo != nil)
        model.dismissNotice()
        #expect(model.notice == nil && model.noticeDeadline == nil)
        model.undo()
        #expect(model.lookup(item.id) == item)

        model.snooze(item, until: .now.addingTimeInterval(3600))
        #expect(model.toolbarNotice?.symbol == "clock.fill")
        model.clearSampleNavigation()
        #expect(model.toolbarNotice == nil && model.noticeDeadline == nil)
    }
}

@Test @MainActor func senderTabsWrapWhenTheToolbarCannotFitAllAddresses() async {
    _ = NSApplication.shared
    await withInbox { model in
        let addresses = ["home@example.org", "work@example.org", "hello@example.org"]
        model.db.mailboxes = addresses.map { Mailbox(email: $0, cursor: "1") }
        model.compose()
        let tabs = SenderTabs(addresses: addresses, selection: addresses[0]) { _ in }
        let toolbar = ReaderToolbar(model: model, compact: false)
        let singleRow = NSHostingController(rootView: tabs.toolbarItem).sizeThatFits(
            in: CGSize(width: 240, height: 120))
        #expect(toolbar.fits(singleRow.width, detailWidth: 820, titleWidth: 110))
        #expect(!toolbar.fits(singleRow.width, detailWidth: 480, titleWidth: 110))
        let wrapped = NSHostingController(rootView: tabs.wrapped).sizeThatFits(in: CGSize(width: 240, height: 120))
        #expect(wrapped.width <= 240 && wrapped.height > singleRow.height * 2)
    }
}

@Test @MainActor func closingOnlyAffectsTheActiveNewMessage() async throws {
    try await withInbox { model in
        model.compose(address: "sam@example.org")
        let original = try #require(model.newMessage)
        model.db.keep(original)
        model.composing?.text = "One more edit"
        let edited = try #require(model.newMessage)
        #expect(model.draftRow == edited)
        model.closeNewMessage(original.id)
        #expect(model.newMessage == nil && model.draftRow == edited)

        model.compose()
        let empty = try #require(model.newMessage)
        model.closeNewMessage(original.id)
        #expect(model.newMessage == empty)
        model.closeNewMessage(empty.id)
        #expect(model.newMessage == nil && model.db.drafts == [edited])
    }
}
