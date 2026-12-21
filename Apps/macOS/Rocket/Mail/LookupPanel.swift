import RocketCore
import SwiftUI

struct LookupPanel: View {
    let m: Model
    let compact: Bool
    @Bindable var lookup: Lookup
    @Environment(\.colorScheme) var scheme
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var hovered: LookupRow.Target?
    @State private var shown = false
    @State private var focus = 0
    private var shape: RoundedRectangle { .init(cornerRadius: 23, style: .continuous) }
    private var dark: Bool { scheme == .dark }
    var body: some View {
        let rows = lookup.rows(in: m, compact: compact)
        let row = lookup.selected(rows)
        let actions = m.choices(row)
        ZStack {
            Color.black.opacity(dark ? 0.30 : 0.16).ignoresSafeArea()
                .onTapGesture { m.quickLookup = nil }.accessibilityHidden(true)
            VStack(spacing: 0) {
                header(rows: rows, row: row, actions: actions)
                if let query = m.gmailQuery(from: lookup) {
                    SearchGmailButton(m: m, query: query, lookup: lookup)
                        .padding(.horizontal, 21).padding(.bottom, 10)
                }
                Divider()
                results(rows, selected: row)
                    .frame(height: resultHeight(rows, actions: actions))
                Divider()
                footer(row)
            }
            .frame(width: 620)
            .background(
                dark ? Color(white: 0.15).opacity(0.81) : Color(white: 0.995).opacity(0.82), in: shape
            )
            .background(.regularMaterial, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.18 : 0.8), lineWidth: 1))
            .shadow(color: .black.opacity(dark ? 0.42 : 0.17), radius: 33, y: 13)
            .shadow(color: .black.opacity(0.11), radius: 4, y: 2)
            .overlay(alignment: .bottomTrailing) {
                if let action = lookup.action, let row {
                    ZStack(alignment: .bottomTrailing) {
                        Color.clear.contentShape(shape).onTapGesture {
                            lookup.action = nil
                            focus += 1
                        }
                        actionMenu(row, actions: actions, selected: action).padding(.trailing, 10)
                    }.padding(.bottom, 48)
                }
            }
            .scaleEffect(shown || reduce ? 1 : 0.98)
            .opacity(shown ? 1 : 0)
            .frame(height: 473, alignment: .top)
            .offset(y: -12)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(
                id: SearchRefresh(request: lookup.request(in: m), revision: lookup.query.isEmpty ? 0 : m.searchRevision)
            ) {
                await lookup.search(in: m)
            }
            .onAppear { withAnimation(reduce ? nil : .easeOut(duration: 0.13)) { shown = true } }
            .onExitCommand { escape() }
            .accessibilityElement(children: .contain).accessibilityLabel("Quick Lookup")
    }

    func resultHeight(_ rows: [LookupRow], actions: [LookupAction]) -> CGFloat {
        guard !rows.isEmpty else { return 174 }
        let headings = Set(rows.map(\.group)).count * 31
        let content = 9 + headings + rows.reduce(0) { $0 + ($1.conversationID == nil ? 35 : 47) }
        let menu = lookup.action == nil ? 0 : 54 + 33 * actions.count
        return CGFloat(min(m.gmailQuery(from: lookup) == nil ? 364 : 334, max(content, menu)))
    }

    func escape() {
        if lookup.action != nil {
            lookup.action = nil
            focus += 1
        } else {
            m.quickLookup = nil
        }
    }
    func header(rows: [LookupRow], row: LookupRow?, actions: [LookupAction]) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .medium)).foregroundStyle(
                .secondary)
            LookupField(
                lookup: lookup, focus: focus,
                step: { n in
                    hovered = nil
                    lookup.step(n, rows: rows, actions: actions)
                }, confirm: { m.performLookup(row, action: lookup.action ?? .open) },
                escape: escape, expand: { lookup.toggleActions(for: row) }
            )
            .frame(height: 32)
            if !lookup.query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    lookup.query = ""
                    focus += 1
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Menu {
                ForEach(LookupScope.allCases, id: \.self) { scope in
                    Button {
                        lookup.scope = scope
                        focus += 1
                    } label: {
                        if scope == lookup.scope {
                            Label(scope.rawValue, systemImage: "checkmark")
                        } else {
                            Text(scope.rawValue)
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(lookup.scope.rawValue).font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }.padding(.horizontal, 10).frame(height: 27)
                    .background(.primary.opacity(0.055), in: .rect(cornerRadius: 8))
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter results")
        }.frame(height: 62).padding(.leading, 21).padding(.trailing, 17)
    }

    @ViewBuilder func results(_ rows: [LookupRow], selected: LookupRow?) -> some View {
        if lookup.searching {
            ProgressView().controlSize(.small).frame(maxHeight: .infinity)
        } else if rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 29, weight: .light))
                    .foregroundStyle(.secondary)
                Text(m.gmailQuery(from: lookup) == nil ? "No matches" : "No matches on this Mac")
                    .font(.system(size: 16, weight: .semibold))
                if lookup.scope != .all {
                    Button("Search everything") {
                        lookup.scope = .all
                        focus += 1
                    }.buttonStyle(.link)
                } else {
                    Text("Try a name, subject, or message.").foregroundStyle(.secondary)
                }
            }.frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: 1).id("top")
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, item in
                            if i == 0 || rows[i - 1].group != item.group {
                                Text(item.group).font(.system(size: 12, weight: .medium)).foregroundStyle(
                                    .secondary
                                )
                                .padding(.leading, 12).frame(height: 31)
                            }
                            result(item, active: selected?.id == item.id).id(item.id)
                        }
                    }.padding(.horizontal, 9).padding(.bottom, 8)
                }.scrollBounceBehavior(.basedOnSize)
                    .onChange(of: selected?.id) {
                        if selected?.id == rows.first?.id {
                            proxy.scrollTo("top", anchor: .top)
                        } else if let id = selected?.id {
                            proxy.scrollTo(id)
                        }
                    }
                    .onChange(of: lookup.query) { proxy.scrollTo("top", anchor: .top) }
                    .onChange(of: lookup.scope) { proxy.scrollTo("top", anchor: .top) }
            }
        }
    }

    func result(_ row: LookupRow, active: Bool) -> some View {
        Button {
            m.performLookup(row)
        } label: {
            HStack(spacing: 11) {
                switch row.id {
                case .chat(let id):
                    if let c = m.visibleItem(id) {
                        Group {
                            if lookup.related[id] != nil {
                                ContactAvatar(name: row.title, agent: c.source.agent, size: 32)
                            } else if let match = c.matchingSender(lookup.query) {
                                ContactAvatar(name: match.author, email: match.mail?.from, size: 32)
                            } else {
                                ConversationAvatar(item: c, name: row.title, size: 32)
                            }
                        }.overlay(alignment: .topTrailing) {
                            if c.unread && row.location == .inbox(.priority) {
                                Circle().fill(.blue).frame(width: 8, height: 8)
                                    .overlay(Circle().stroke(dark ? Color.black : .white, lineWidth: 1.3))
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        marked(row.title).font(.system(size: 14, weight: .semibold))
                        marked(row.subtitle).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    if let place = row.location {
                        HStack(spacing: 5) {
                            Image(systemName: place.symbol).font(.system(size: 12))
                            Text(place.title)
                        }.fixedSize().font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                case .command(let cmd):
                    Image(systemName: cmd.symbol).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 32)
                    marked(row.title).font(.system(size: 14, weight: .medium))
                    Spacer()
                    keycaps(cmd.keys)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: row.conversationID != nil ? 47 : 35)
            .background(
                active
                    ? Color.accentColor.opacity(dark ? 0.25 : 0.115)
                    : hovered == row.id ? Color.primary.opacity(0.055) : Color.clear,
                in: .rect(cornerRadius: 10)
            )
            .contentShape(.rect)
        }.buttonStyle(.plain)
            .onHover { over in if over { hovered = row.id } else if hovered == row.id { hovered = nil } }
            .accessibilityAddTraits(active ? .isSelected : [])
    }

    func marked(_ label: String) -> Text {
        var text = AttributedString(label)
        for token in lookup.query.trimmed.split(whereSeparator: \.isWhitespace) {
            if let range = text.range(
                of: String(token), options: [.caseInsensitive, .diacriticInsensitive])
            {
                text[range].foregroundColor = .accentColor
                text[range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return Text(text)
    }

    func keycaps(_ keys: [String]) -> some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 3).frame(minWidth: 20, minHeight: 20)
                    .background(.primary.opacity(dark ? 0.105 : 0.065), in: .rect(cornerRadius: 5))
            }
        }.fixedSize()
    }
    func footer(_ row: LookupRow?) -> some View {
        HStack(spacing: 7) {
            if row != nil {
                keycaps(["↑", "↓"])
                Text("Navigate").foregroundStyle(.secondary)
            } else {
                keycaps(["esc"])
                Text("Close").foregroundStyle(.secondary)
            }
            Spacer()
            if let row {
                Button {
                    m.performLookup(row, action: lookup.action ?? .open)
                } label: {
                    HStack(spacing: 7) {
                        Text(
                            lookup.action?.rawValue ?? (row.conversationID == nil ? "Run" : "Open Conversation")
                        ).fontWeight(.medium)
                        keycaps(["↩"])
                    }
                }.buttonStyle(.plain)
                if row.conversationID != nil {
                    Divider().frame(height: 16).padding(.horizontal, 6)
                    Button {
                        lookup.toggleActions(for: row)
                        focus += 1
                    } label: {
                        HStack(spacing: 7) {
                            Text("Actions").foregroundStyle(lookup.action != nil ? Color.accentColor : .secondary)
                            keycaps(["⇥"])
                        }
                    }.buttonStyle(.plain).help("Actions  ⇥")
                }
            }
        }.font(.system(size: 12.5)).padding(.horizontal, 19).frame(height: 45)
            .background(.primary.opacity(0.018))
    }

    func actionMenu(_ row: LookupRow, actions: [LookupAction], selected: LookupAction) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(row.title).lineLimit(1).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary).padding(.horizontal, 10).frame(height: 28)
            ForEach(actions, id: \.self) { item in
                Button {
                    m.performLookup(row, action: item)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.symbol).frame(width: 18)
                        Text(item.rawValue)
                        Spacer()
                        if item == selected { Image(systemName: "return").font(.caption) }
                    }.padding(.horizontal, 10).frame(height: 32)
                        .foregroundStyle(item == selected ? Color.white : .primary)
                        .background(item == selected ? Color.accentColor : .clear, in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }.buttonStyle(.plain)
            }
        }.font(.system(size: 13.5)).padding(6).frame(width: 236)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 5)
    }
}
