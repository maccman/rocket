import RocketCore
import SwiftUI

struct SearchGmailButton: View {
    let m: Model
    let query: GmailQuery
    var lookup: Lookup?

    var body: some View {
        let addresses = query.accounts.compactMap { m.db.mailbox(for: $0)?.email }
        let scope = addresses.count == 1 ? addresses[0] : "\(addresses.count) accounts"
        Button {
            m.searchGmail(query, from: lookup)
        } label: {
            HStack(spacing: 7) {
                Label("Search Gmail", systemImage: "cloud").fontWeight(.medium).fixedSize().foregroundStyle(.tint)
                if lookup != nil || m.route.filters.mailAccount == nil {
                    Text(verbatim: scope).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("⇧⌘F").foregroundStyle(.secondary).fixedSize()
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).font(.callout)
        .help("Send this query to Gmail for " + addresses.joined(separator: ", "))
    }
}

struct GmailSearchStatus: View {
    let m: Model
    let search: GmailSearch
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if search.opening != nil {
                    ProgressView().controlSize(.mini)
                    Text("Opening conversation…")
                    Spacer()
                    Button("Cancel") { search.cancelOpening() }
                } else if search.loading != nil {
                    ProgressView().controlSize(.mini)
                    Text("Searching Gmail…")
                    Spacer()
                    Button("Cancel") { m.gmailSearch = nil }
                } else {
                    Text(count == 0 && !search.failures.isEmpty ? "Gmail unavailable" : "Gmail · \(count)")
                        .fontWeight(.medium)
                    if search.hasMore {
                        Button("More") { search.load(in: m) }.accessibilityLabel("More Gmail results")
                    }
                    if !search.failures.isEmpty {
                        Button("Retry") { search.load(in: m, retry: true) }
                    }
                    Spacer()
                    Button("Local only") { m.gmailSearch = nil }
                }
            }
            ForEach(search.query.accounts) { account in
                if let failure = search.failures[account] {
                    Text(verbatim: m.accountName(account) + " · " + failure)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = search.openError { Text(error) }
        }.buttonStyle(.link).font(.callout)
    }
}
