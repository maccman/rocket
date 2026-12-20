import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import Rocket
@testable import RocketCore

private func file(_ id: String, name: String = "Sample.pdf", size: Int = 3) -> MailAttachment {
    MailAttachment(account: "me@example.org", message: "post", part: MailPart(id: id, name: name, size: size))
}

private actor Downloads {
    var count = 0
    func data() async throws -> Data {
        count += 1
        try await Task.sleep(for: .milliseconds(12))
        return Data("PDF".utf8)
    }
}

@Test @MainActor func previewsCoalesceEvictAndSaveIndependentCopies() async throws {
    let server = Downloads()
    let store = AttachmentStore(limit: 5) { _ in try await server.data() }
    defer { store.clear() }
    let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: target) }
    let first = file("one", name: "../../invoice.pdf")
    async let preview = store.url(for: first)
    async let thumbnail = store.url(for: first, automatic: true)
    let (a, b) = try await (preview, thumbnail)
    #expect(a == b && a.lastPathComponent == "invoice.pdf")
    #expect(await server.count == 1)
    try await store.save(first, to: target)
    #expect(await server.count == 1)
    let second = try await store.url(for: file("two", name: "invoice.pdf"))
    #expect(!FileManager.default.fileExists(atPath: a.path))
    #expect(FileManager.default.fileExists(atPath: second.path))
    store.clear()
    #expect(!FileManager.default.fileExists(atPath: second.path))
    #expect(try Data(contentsOf: target) == Data("PDF".utf8))
    #expect(file("bad", name: "..").name == "Attachment")
}

@Test @MainActor func scrollNeverFetchesArchivesOrLargeFilesAndClearCancelsDownloads() async throws {
    let server = Downloads()
    let store = AttachmentStore { _ in try await server.data() }
    defer { store.clear() }
    for blocked in [file("large", size: 8_000_001), file("zip", name: "work.zip")] {
        await #expect(throws: CancellationError.self) { try await store.url(for: blocked, automatic: true) }
    }
    #expect(await server.count == 0)
    let task = Task { try await store.url(for: file("pdf")) }
    while await server.count == 0 { await Task.yield() }
    store.clear()
    await #expect(throws: CancellationError.self) { try await task.value }
}

@Test @MainActor func incompleteDownloadsNeverReachQuickLookOrSavedCopies() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let store = AttachmentStore(limit: 5) { _ in Data([1]) }
    defer {
        store.clear()
        try? FileManager.default.removeItem(at: root)
    }
    let truncated = file("small")
    await #expect(throws: Problem.self) { try await store.url(for: truncated) }
    await #expect(throws: Problem.self) { try await store.saveAll([truncated], to: root) }
    await #expect(throws: Problem.self) { try await store.saveAll([file("large", size: 10)], to: root) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test @MainActor func bulkSaveNeverOverwritesExistingDownloadsOrSameNamedParts() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let store = AttachmentStore { Data($0.part.id.utf8) }
    defer {
        store.clear()
        try? FileManager.default.removeItem(at: root)
    }
    let original = root.appendingPathComponent("Sample.pdf")
    try Data("original".utf8).write(to: original)
    try await store.saveAll([file("one", name: "../../Sample.pdf"), file("two")], to: root)
    #expect(try Data(contentsOf: original) == Data("original".utf8))
    #expect(try Data(contentsOf: root.appendingPathComponent("Sample 2.pdf")) == Data("one".utf8))
    #expect(try Data(contentsOf: root.appendingPathComponent("Sample 3.pdf")) == Data("two".utf8))
}

@Test @MainActor func attachmentImportsKeepTheLatestDraftAndRejectPartialBatches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("invoice 1.txt")
    let b = root.appendingPathComponent("Résumé.pdf")
    try Data("one".utf8).write(to: a)
    try Data("two".utf8).write(to: b)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    #expect(board.writeObjects([b as NSURL, a as NSURL]))
    try await withInbox { m in
        m.attachToMessage(AttachmentSource.paste(from: board))
        #expect(m.composeImport.busy)
        let active = try #require(m.newMessage)
        m.closeNewMessage(active.id)
        #expect(m.newMessage == active)
        m.discardNewMessage(active.id)
        #expect(m.newMessage == active)
        m.composing?.to = "anna@example.org"
        m.composing?.text = "Edited while copying"
        await m.composeImport.job?.value
        let draft = try #require(m.newMessage)
        #expect(draft.files.map(\.name) == [b.lastPathComponent, a.lastPathComponent])
        #expect(draft.to == "anna@example.org" && draft.text == "Edited while copying")
        #expect(m.db.drafts == [draft] && m.pendingSend == nil)
        m.attachToMessage([.local(a)])
        await m.composeImport.job?.value
        #expect(m.composing == draft)
        try Data("replacement".utf8).write(to: a)
        m.attachToMessage([.local(a), .local(root)])
        await m.composeImport.job?.value
        #expect(
            m.composeImport.issue?.contains("ZIP") == true && m.composeImport.blocksSend,
            "\(m.composeImport.issue ?? "")")
        #expect(m.composing == draft)
        m.composeImport.cancel()
        let provider = NSItemProvider(item: a as NSURL, typeIdentifier: UTType.fileURL.identifier)
        m.attachToMessage([.drop(provider)])
        await m.composeImport.job?.value
        #expect(m.composeImport.issue == nil)
        #expect(m.composing?.files.map(\.data) == [Data("two".utf8), Data("one".utf8), Data("replacement".utf8)])
        m.attachToMessage([.local(b)])
        let cancelled = m.composeImport.job
        m.compose()
        await cancelled?.value
        #expect(m.composing?.files.isEmpty == true && m.composing?.id != draft.id)
        #expect(m.db.drafts.first?.files.count == 3)
        #expect(throws: Problem.self) { try MailFile.read(a, remaining: 4) }
        #expect(throws: Problem.self) { try MailFile.read(URL(string: "https://example.org")!, remaining: 99) }
        #expect(throws: Problem.self) {
            try MailFile.checkSize(MailFile.limit + 1, remaining: MailFile.limit, name: "large")
        }
    }
}

@Test @MainActor func pastePrefersFilesOverIconsAndLeavesTextToAppKit() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let image = NSImage(size: NSSize(width: 8, height: 8))
    image.lockFocus()
    NSColor.blue.setFill()
    NSRect(x: 0, y: 0, width: 8, height: 8).fill()
    image.unlockFocus()
    let tiff = try #require(image.tiffRepresentation)
    board.setData(tiff, forType: .tiff)
    board.setString("Formatted content", forType: .string)
    #expect(AttachmentSource.paste(from: board).isEmpty)
    board.clearContents()
    board.setData(tiff, forType: .tiff)
    try await withInbox { m in
        m.attachToMessage(AttachmentSource.paste(from: board))
        m.attachToMessage(AttachmentSource.paste(from: board))
        await m.composeImport.job?.value
        let files = try #require(m.composing?.files)
        #expect(files.map(\.name) == ["Pasted Image.png", "Pasted Image 2.png"])
        #expect(files.allSatisfy { $0.data.starts(with: [137, 80, 78, 71]) })
    }
}

@Test @MainActor func forwardCopiesOnlyTheSelectedExternalMessagesFiles() async throws {
    try await withInbox { m in
        var item = Samples.support()
        let box = Mailbox(email: try #require(item.mailAccount), cursor: "1")
        m.db.mailboxes = [box]
        m.db.directory = Samples.members
        m.db.teammates = Set(Samples.members.map(\.email))
        item.id = box.threadID("test")
        item.destination = .gmail(
            thread: "test", to: "anna@pine.example", messageID: "<id@example.org>", subject: item.title)
        func attach(_ files: [MailPart], to index: Int) throws {
            let mail = try #require(item.posts[index].mail)
            item.posts[index].mail = Envelope(
                from: mail.from, to: mail.to, cc: mail.cc, replyTo: mail.replyTo,
                messageID: mail.messageID, references: mail.references, attachments: files, authenticated: true)
        }
        let original = MailFile(name: "invoice.pdf", data: Data("invoice".utf8))
        let secret = MailFile(name: "notes.pdf", data: Data("internal".utf8))
        var logo = MailFile(name: "logo.png", data: Data([1])).part
        logo.decoration = true
        try attach([secret.part], to: 0)
        try attach([original.part, logo], to: 3)
        try attach([secret.part], to: 4)
        m.db.items = [item]
        m.forwardEmail(item)
        #expect(m.composeImport.blocksSend)
        await m.composeImport.job?.value
        let draft = try #require(m.newMessage)
        #expect(draft.to.isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty && draft.thread == nil)
        #expect(draft.files.map(\.name) == [original.name])
        #expect(draft.files.map(\.data) == [original.data])
        #expect(m.db.drafts.first == draft && m.pendingSend == nil)
        m.leaveNewMessage()
        var incomplete = original.part
        incomplete.size += 1
        try attach([incomplete], to: 3)
        m.db.items = [item]
        m.forwardEmail(item)
        await m.composeImport.job?.value
        #expect(m.composing?.files.isEmpty == true && m.composeImport.blocksSend)
        #expect(m.composeImport.issue?.contains(original.name) == true)
        m.leaveNewMessage()
        try attach([original.part, MailPart(id: "large", name: "big", size: MailFile.limit)], to: 3)
        m.db.items = [item]
        m.forwardEmail(item)
        await m.composeImport.job?.value
        #expect(m.composeImport.issue?.contains("18 MB") == true)
        #expect(m.composing?.files.isEmpty == true && m.composeImport.blocksSend)
    }
}

@Test @MainActor func pendingAttachmentsNeverChangeWhenWritingTheNextReply() async throws {
    try await withInbox { m in
        var item = Samples.support()
        item.replyProposal = nil
        m.db.items = [item]
        m.open(item.id)
        let c = m.db.conversation(for: item)
        let mode = try #require(c.latestReply)
        let reply = InlineReply(model: m, conversation: c, mode: mode)
        let invoice = MailFile(name: "invoice.pdf", data: Data([1, 2]))
        let second = MailFile(name: "contract.pdf", data: Data([3]))
        try reply.updateFiles([invoice])
        let current = m.db.conversation(for: try #require(m.item))
        let draft = try current.draft(for: mode)
        try m.queueSend(draft, delay: .seconds(60))
        let pending = try #require(m.pendingSend)
        #expect(throws: Problem.self) { try reply.updateFiles([second]) }
        let next = InlineReply(model: m, conversation: current, mode: mode)
        try next.updateFiles([second])
        m.nextMessage(after: pending.outgoing).wrappedValue = "Only the next message"
        #expect(m.pendingSend?.message.files == [invoice])
        #expect(m.pendingSend?.outgoing.post.mail?.attachments == [invoice.part])
        m.undoSend(pending.id)
        #expect(m.item?.files(for: mode) == [invoice] && m.item?.files(for: .team).isEmpty == true)
        #expect(m.db.drafts.first?.files == [second] && m.db.drafts.first?.to.isEmpty == true)
        #expect(throws: Problem.self) { try next.updateFiles([]) }
    }
}

@Test @MainActor func fullEditorRoutesFilesAroundNativeTextInsertionAndKeepsEditableText() async throws {
    _ = NSApplication.shared
    try await withInbox { model in
        var draft = MailDraft()
        draft.thread = "thread"
        draft.to = "anna@example.org"
        draft.subject = "Re: " + String(repeating: "Long subject ", count: 20)
        draft.text = "Review"
        model.composing = draft
        let window = ComposerWindow(
            hosting: ComposeView(m: model, draft: draft)
                .environment(model.photos).environment(\.colorScheme, .dark))
        defer { window.close() }
        let editor = try await window.focusedEditor()
        let attachment = MailFile(name: String(repeating: "long name ", count: 18) + ".txt", data: Data([3]))
        let source = MailAttachment(account: "", message: "local", part: attachment.part)
        model.attachToMessage([.received(source)])
        await model.composeImport.job?.value
        try await Task.sleep(for: .milliseconds(100))
        window.contentView?.layoutSubtreeIfNeeded()
        // Simulate AppKit restoring its default registrations after changing focus.
        editor.registerForDraggedTypes([.fileURL, .string])
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        #expect(editor.registeredDraggedTypes.contains(.string))
        #expect(!editor.registeredDraggedTypes.contains(.init("NSFilenamesPboardType")))
        #expect(!editor.registeredDraggedTypes.contains(.fileURL))
        #expect(editor.string == draft.text && model.composing?.files.first?.data == attachment.data)
        editor.insertText("!", replacementRange: NSRange(location: 6, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.db.drafts.first?.text == "Review!" && model.db.drafts.first?.files.first?.name == attachment.name)
    }
}
