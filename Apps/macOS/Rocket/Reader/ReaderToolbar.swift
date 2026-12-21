import RocketCore
import SwiftUI

struct ReaderToolbar: ViewModifier {
    let model: Model
    let compact: Bool
    @State private var detailWidth: CGFloat = 0
    @State private var titleWidth: CGFloat = 0
    @State private var senderWidth: CGFloat = 0
    @State private var measurement: Measurement?

    private struct Measurement: Equatable {
        let id: UUID
        let width: CGFloat
    }

    private var senderTabs: SenderTabs? {
        guard let draft = model.newMessage, !model.db.mailboxes.isEmpty else { return nil }
        return SenderTabs(addresses: model.db.mailboxes.map(\.email), selection: draft.from) {
            [id = draft.id] address in
            guard model.newMessage?.id == id else { return }
            model.composing?.from = address
        }
    }

    func body(content: Content) -> some View {
        // A full reply sheet blocks the window toolbar and hosts the send badge itself.
        let notice = model.composing?.thread != nil && model.pendingSend != nil ? nil : model.toolbarNotice
        let width = measurement?.id == notice?.id ? measurement?.width : nil
        let senders = senderTabs
        let inToolbar =
            senders != nil && senderWidth > 0
            && fits(senderWidth, detailWidth: detailWidth, titleWidth: titleWidth)
        let inline =
            width.map {
                fits($0 + (inToolbar ? senderWidth + 16 : 0), detailWidth: detailWidth, titleWidth: titleWidth)
            } ?? false
        content
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                detailWidth = $0
            }
            .background {
                // Keep all From addresses visible instead of letting AppKit put them in overflow.
                if let senders {
                    senders.toolbarItem.hidden()
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            senderWidth = $0
                        }
                }
                // Measure the full label and all actions before adding a toolbar item.
                // Letting AppKit handle overflow would hide Archive and Snooze.
                if let notice {
                    NoticeBadge(model: model, notice: notice).fixedSize().hidden()
                        .onGeometryChange(for: Measurement.self) {
                            Measurement(id: notice.id, width: $0.size.width)
                        } action: {
                            measurement = $0
                        }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let senders, senderWidth > 0, !inToolbar {
                        senders.wrapped.padding(.horizontal, 24).padding(.vertical, 6)
                    }
                    if let notice, width != nil, !inline {
                        badge(notice)
                            .padding(.horizontal, 16).padding(.vertical, 6)
                            .frame(maxWidth: .infinity).background(Color.paper)
                    }
                }
            }
            // The reader already provides the window title. Replace the system's
            // empty title slot with flexible space so actions stay right-aligned.
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ReaderTitle(m: model)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.width
                        } action: {
                            titleWidth = $0
                        }
                }.sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .automatic)
                if let senders, inToolbar {
                    ToolbarItem(placement: .primaryAction) {
                        senders.toolbarItem
                    }.sharedBackgroundVisibility(.hidden)
                }
                if let notice, inline {
                    ToolbarItem(placement: .automatic) {
                        badge(notice).fixedSize().padding(.trailing, 16)
                    }.sharedBackgroundVisibility(.hidden)
                }
            }
    }

    func fits(_ width: CGFloat, detailWidth: CGFloat, titleWidth: CGFloat) -> Bool {
        // In avatar mode the traffic lights and sidebar controls share this toolbar.
        let leading: CGFloat = compact ? 146 : 8
        let actions: CGFloat
        if model.newMessage != nil || model.firstMessage != nil {
            actions = 0  // Sender tabs are measured at their intrinsic width.
        } else if model.item != nil {
            actions = 160  // Up to four reader buttons
        } else {
            actions = 0
        }
        // Leave space on both sides of the badge, including its 16 pt trailing padding.
        let spacing: CGFloat = 40
        return titleWidth > 0 && width + titleWidth + leading + actions + spacing <= detailWidth
    }

    private func badge(_ notice: ActionNotice) -> some View {
        NoticeBadge(model: model, notice: notice)
            .contentShape(.rect)
            .onHover { model.setNoticePaused($0, id: notice.id) }
            .onDisappear { model.setNoticePaused(false, id: notice.id) }
            .id(notice.id)
    }
}

struct NoticeBadge: View {
    let model: Model
    let notice: ActionNotice
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let send = model.pendingSend?.id == notice.id ? model.pendingSend : nil
        let dark = scheme == .dark
        let ink = dark ? Color(white: 0.09) : .white
        let surface = dark ? Color(white: 0.97) : Color(red: 0.12, green: 0.137, blue: 0.17)
        HStack(spacing: 9) {
            Image(systemName: notice.symbol)
                .font(.system(size: 15, weight: .medium)).frame(width: 20).accessibilityHidden(true)
            Text(verbatim: notice.text).font(.system(size: 13, weight: .medium))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(
                    send?.outgoing.recipients ?? notice.text)
            if let undo = notice.undo, let id = undo.priorityID, let item = model.visibleItem(id),
                let example = model.db.priorityCorrections?.last, example.canEmphasize
            {
                Button(example.priority ? "Show more like this" : "Show fewer like this") {
                    guard model.toolbarNotice?.id == notice.id else { return }
                    model.db.emphasizePriority(item)
                    model.notify("Preference strengthened", undo: undo)
                }.fontWeight(.semibold).fixedSize()
            }
            if send != nil || notice.undo != nil {
                let label = send == nil ? "Undo" : "Undo send"
                Button {
                    model.undoToolbarNotice(notice.id)
                } label: {
                    Text("Undo").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 13).frame(height: 24)
                        .foregroundStyle(surface).background(ink, in: .capsule)
                }.fixedSize().padding(.leading, 9).accessibilityLabel(label).help(label + "  " + Shortcut.undo.label)
            }
            Button {
                model.dismissToolbarNotice(notice.id)
            } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 26).contentShape(.rect)
            }.accessibilityLabel("Dismiss confirmation").help("Dismiss")
        }
        .buttonStyle(.plain).foregroundStyle(ink)
        .padding(.leading, 15).padding(.trailing, 7).padding(.vertical, 5)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(surface.opacity(opaque ? 1 : 0.94))
                .glassEffect(.regular, in: shape)
                .overlay { shape.strokeBorder(.white.opacity(dark ? 0.28 : 0.13)) }
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }
}
