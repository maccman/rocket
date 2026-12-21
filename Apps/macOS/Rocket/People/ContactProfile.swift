import AppKit
import RocketCore
import SwiftUI

struct DirectoryAvatar: View {
    let person: Identity
    let size: CGFloat

    var body: some View {
        ContactAvatar(
            name: person.name, email: person.email, agent: person.kind == .agent, group: person.kind == .group,
            size: size
        )
        .overlay { Circle().strokeBorder(Color.ink.opacity(0.1)) }
    }
}

struct ContactKind: View {
    let person: Identity

    var body: some View {
        if person.kind != .human {
            let group = person.kind == .group
            Text(person.kind.rawValue).font(.system(size: 11, weight: .medium))
                .foregroundStyle(group ? Color.paired(0x126A5D, 0x90DCCF) : Color.paired(0x6348B2, 0xC7B7FF))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(
                    group ? Color.paired(0xDDF4EE, 0x233F3D) : Color.paired(0xECE8FF, 0x393256),
                    in: .rect(cornerRadius: 5)
                )
                .fixedSize()
        }
    }
}

struct ContactProfile: View {
    let m: Model

    var body: some View {
        if let person = m.contactBook.directory(in: m.db).selected {
            ScrollView {
                VStack(spacing: 0) {
                    ContactCover()
                    VStack(alignment: .leading, spacing: 0) {
                        actions(person)
                        HStack(spacing: 9) {
                            Text(verbatim: person.name).font(.system(size: 26, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            ContactKind(person: person)
                            if person.isOnTeam(m.db.teammates) {
                                HStack(spacing: 4) {
                                    Image(systemName: "lock").font(.system(size: 10))
                                    Text("Team")
                                }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(.primary.opacity(0.055), in: .rect(cornerRadius: 7)).fixedSize()
                            }
                        }.padding(.top, 7)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                Text(verbatim: "@" + person.handle)
                                Text("·").fontWeight(.semibold)
                                address(person.email)
                            }.fixedSize()
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: "@" + person.handle).textSelection(.enabled)
                                address(person.email)
                            }
                        }.font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 7)
                        ContactHistory(m: m, email: person.email).padding(.top, 36)
                    }.padding(.horizontal, 34).padding(.bottom, 22)
                }
            }
            .id(person.handle + "@" + person.email)
            .scrollEdgeEffectHidden(true, for: .top)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .ignoresSafeArea(.container, edges: .top)
        } else if m.db.people.isEmpty {
            ContentUnavailableView {
                Label("Everyone you work with", systemImage: "person.2")
            } description: {
                Text("Add people, agents and group addresses. Type @ in a new message to find them.")
            } actions: {
                Button("Add Person") { m.contactBook.editing = Identity() }
                Button("Import Directory…") { m.contactBook.load(in: m) }
            }
        } else {
            ContentUnavailableView {
                Label("No people found", systemImage: "magnifyingglass")
            } actions: {
                Button("Clear Search") { m.contactBook.query = "" }
            }
        }
    }

    private func address(_ email: String) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: email).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(email, forType: .string) {
                    m.notify("Email address copied", symbol: "checkmark")
                }
            } label: {
                Image(systemName: "doc.on.doc").font(.system(size: 12)).frame(width: 22, height: 22)
            }.buttonStyle(Hover()).help("Copy email address").accessibilityLabel("Copy email address")
        }
    }

    private func actions(_ person: Identity) -> some View {
        HStack(spacing: 8) {
            DirectoryAvatar(person: person, size: 84)
                .background(Circle().fill(Color.paper).padding(-4).shadow(color: .black.opacity(0.08), radius: 3, y: 1))
                .padding(.top, -40)
            Spacer(minLength: 0)
            Button {
                m.compose(address: person.email)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "envelope")
                    Text("Message")
                }.padding(.horizontal, 15).frame(height: 34)
                    .foregroundStyle(.white).background(Color(red: 0.26, green: 0.37, blue: 0.90), in: .capsule)
            }
            Button {
                m.contactBook.editing = person
            } label: {
                Text("Edit").padding(.horizontal, 15).frame(height: 34).background(.primary.opacity(0.06), in: .capsule)
            }
            Menu {
                ContactActions(m: m, person: person)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .bold))
                    .frame(width: 34, height: 34)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .frame(width: 34, height: 34).background(.primary.opacity(0.06), in: .circle)
            .id(m.photos.revision)
            .help("Contact options").accessibilityLabel("Actions for " + person.name)
        }.font(.system(size: 13, weight: .medium)).buttonStyle(.plain).frame(height: 64)
    }
}

private struct ContactCover: View {
    @Environment(\.colorScheme) private var scheme
    private static let dawn = load("ContactDawn")
    private static let dusk = load("ContactDusk")

    private static func load(_ name: String) -> NSImage? {
        let url =
            Bundle.main.url(forResource: name, withExtension: "jpg")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
                "Resources/" + name + ".jpg")
        return NSImage(contentsOf: url)
    }

    var body: some View {
        Color.clear.frame(height: 174).overlay {
            if let image = scheme == .dark ? Self.dusk : Self.dawn {
                Image(nsImage: image).resizable().scaledToFill()
            }
        }.clipped().accessibilityHidden(true)
    }
}

private struct ContactHistory: View {
    let m: Model
    let email: String
    @State private var ids: [String]?
    @AppStorage(ConversationLayout.previews) private var showPreviews = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent conversations").font(.system(size: 17, weight: .semibold)).padding(.bottom, 6)
            if let ids {
                if ids.isEmpty {
                    Text("No conversations yet").foregroundStyle(.secondary).padding(.vertical, 16)
                }
                ForEach(ids, id: \.self) { id in
                    if let item = m.visibleItem(id) {
                        if id != ids.first { Divider() }
                        row(item)
                    }
                }
            } else {
                ProgressView().controlSize(.small).padding(.vertical, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: m.dbGeneration) {
            let result = await m.db.recentConversations(with: email, index: m.conversations)
            if !Task.isCancelled { ids = result }
        }
    }

    private func row(_ item: Item) -> some View {
        let last = m.conversations.latest(in: item)
        let preview = showPreviews ? ConversationRow.excerpt(item: item, last: last, team: m.db.team) : ""
        return Button {
            m.open(item.id)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    Text(verbatim: item.title.fallback("(No subject)"))
                        .font(.system(size: 14, weight: item.unread ? .semibold : .medium))
                        .overlay(alignment: .leading) {
                            if item.unread { Circle().fill(.tint).frame(width: 7, height: 7).offset(x: -15) }
                        }
                    Spacer(minLength: 0)
                    Text(ConversationRow.timestamp(last?.date ?? item.date, now: m.clock))
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
                }
                if !preview.isEmpty {
                    Text(verbatim: preview).font(.system(size: 13.5)).foregroundStyle(.secondary)
                }
            }.lineLimit(1).padding(.horizontal, 12).padding(.vertical, 17)
        }
        .buttonStyle(Hover()).padding(.horizontal, -12)
        .accessibilityValue(item.unread ? "Unread" : "Read")
        .help(item.title)
    }
}
