import Network
import RocketCore
import SwiftUI

@main
struct RocketApp: App {
    @UIApplicationDelegateAdaptor(RocketDelegate.self) private var inbox

    var body: some Scene {
        WindowGroup { InboxLoader(inbox: inbox) }
    }
}

private struct InboxLoader: View {
    @ObservedObject var inbox: RocketDelegate

    var body: some View {
        if let model = inbox.model {
            RocketWindow(m: model)
                .environment(model.photos)
        } else if let problem = inbox.problem {
            ContentUnavailableView {
                Label("Couldn’t open Rocket", systemImage: "lock")
            } description: {
                Text(problem)
            } actions: {
                Button("Try again", action: inbox.load)
            }
        } else {
            ProgressView("Opening Rocket…")
                .onAppear(perform: inbox.load)
        }
    }
}

@MainActor final class RocketDelegate: NSObject, UIApplicationDelegate, ObservableObject {
    @Published private(set) var model: Model?
    @Published private(set) var problem: String?
    private var notifications: MailNotifications?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        #if DEBUG
            if LocalPaths.testID != nil || NSClassFromString("XCTestCase") != nil { return true }
        #endif
        notifications = MailNotifications.install()
        registerMailRefresh()
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        if let model { model.receiveLockedMail() } else { load() }
    }

    private func makeInbox(folder: URL) throws -> Model {
        #if DEBUG
            // UI tests never access the user's mailbox credentials or contact store.
            if LocalPaths.testID != nil {
                let offline = AccountAccess(
                    read: { _, _ in throw URLError(.notConnectedToInternet) },
                    save: { _, _ in throw URLError(.notConnectedToInternet) },
                    backup: { _ in throw URLError(.notConnectedToInternet) },
                    remove: { _ in },
                    transport: Transport { _ in throw URLError(.notConnectedToInternet) },
                    setLockedAccess: { _, _ in }, lockedAccess: { _ in false })
                let summaries = SummaryQueue(
                    available: { ProcessInfo.processInfo.environment["ROCKET_TEST_SUMMARIES"] == "1" },
                    generate: { _ in
                        ThreadDigest([
                            "Anna wants to keep the original invoice number.",
                            "She needs the November invoice reissued under Pine Studio LLC.",
                        ])
                    })
                let m = Model(folder: folder, contactPermission: nil, summaries: summaries, access: offline)
                if ProcessInfo.processInfo.environment["ROCKET_TEST_ACCOUNT"] == "1",
                    m.writable, m.db.preferences.onboarding != nil
                {
                    let waiting = ProcessInfo.processInfo.environment["ROCKET_TEST_IMPORT"] == "1"
                    let mailbox = Mailbox(email: "willow@studio.example", cursor: waiting ? "" : "1")
                    _ = try m.db.addMailbox(mailbox)
                    m.db.setPaused(!waiting, for: mailbox.id)
                    m.gmailClientIDs[mailbox.id] = "previous-client"
                    if ProcessInfo.processInfo.environment["ROCKET_TEST_PROVIDER"] == "1" {
                        m.db.preferences.geminiProject = "example-cloud"
                    }
                    m.finishWelcome(samples: false)
                }
                return m
            }
        #endif
        return Model(folder: folder, contactPermission: ContactPhotoPermission())
    }

    func load() {
        guard model == nil, UIApplication.shared.isProtectedDataAvailable else { return }
        do {
            let folder = LocalPaths.support
            try LocalPaths.prepare(folder)
            let m = try makeInbox(folder: folder)
            guard m.writable else {
                problem = m.error
                return
            }
            notifications?.attach(to: m)
            m.receiveLockedMail()
            if m.db.preferences.onboarding?.step == .welcome && m.db.mailboxes.isEmpty {
                m.resetSamples()
            }
            model = m
        } catch {
            problem = error.localizedDescription
        }
    }
}

extension Model {
    func resetSamples() {
        clearSampleNavigation()
        for item in db.items where item.sample { summaries.cancel(id: item.id) }
        let cover = Bundle.main.url(forResource: "ContactDawn", withExtension: "jpg")
            .flatMap { try? Data(contentsOf: $0) }
            .map { MailFile(name: "Sunrise.jpg", data: $0) }
        db.items.removeAll(where: \.sample)
        db.items += Samples.mail(cover: cover)
        db.preferences.showSample = true
        save()
    }

    func finishWelcome(samples: Bool) {
        db.preferences.showSample = samples
        db.preferences.onboarding = nil
        route = Route()
        save()
    }
}

private struct RocketWindow: View {
    @Bindable var m: Model
    @Environment(\.scenePhase) private var phase
    @AppStorage("privacyCover") private var privacyCover = true
    @State private var settings = false

    private var scheme: ColorScheme? {
        switch m.db.preferences.appearance {
        case "Light": .light
        case "Dark": .dark
        default: nil
        }
    }

    var body: some View {
        ZStack {
            if m.db.preferences.onboarding != nil && m.db.mailboxes.isEmpty {
                Welcome(m: m)
            } else {
                MailHome(m: m, settings: $settings)
            }
        }
        .preferredColorScheme(scheme)
        .sheet(isPresented: $settings) {
            SettingsHome(m: m)
                .preferredColorScheme(scheme)
        }
        .onChange(of: m.settingsRequest) { settings = true }
        .mailNotifications(m)
        .onChange(of: m.backgroundMailEnabled, initial: true) { m.scheduleMailRefresh() }
        .onChange(of: phase, initial: true) {
            if phase == .active {
                m.receiveLockedMail()
                m.tick()
                m.becameActive()
            } else {
                m.appActive = false
                if phase == .background {
                    if let draft = m.composing { m.db.keep(draft) }
                    if m.save() {
                        for box in m.db.activeMailboxes { m.prepareLockedCheck(box.id) }
                    }
                    m.scheduleMailRefresh()
                }
            }
        }
        .task(id: phase == .background) {
            // A permission sheet briefly makes the scene inactive during launch.
            guard phase != .background, m.restoringGmail else { return }
            await m.restoreGmail()
            if m.appActive { m.becameActive() }
        }
        .task(id: phase == .active ? m.nextRefresh : nil) {
            if phase == .active { await m.waitForRefresh() }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            for await path in NWPathMonitor() where path.status == .satisfied {
                guard !Task.isCancelled, m.appActive else { return }
                if m.retries.values.contains(where: \.offline) { m.wake(fromSleep: false) }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            await m.refreshContactPhotos()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                m.periodicCheck()
            }
        }
        .task(id: m.useMacPhotos) { await m.refreshContactPhotos() }
        .task(id: SearchRefresh(request: m.searchRequest, revision: m.searchRevision)) { await m.runSearch() }
        .background { AppSwitcherPrivacy(enabled: privacyCover).allowsHitTesting(false) }
        .mailAlert(m, enabled: !settings && m.composing == nil)
    }
}

struct PrivacyCover: View {
    var body: some View {
        Color.paper.ignoresSafeArea().overlay {
            Artwork.rocket.resizable().scaledToFit().frame(width: 104)
        }.accessibilityHidden(true)
    }
}

extension View {
    func mailAlert(_ m: Model, enabled: Bool = true) -> some View {
        alert(
            "Rocket",
            isPresented: Binding(
                get: { enabled && m.error != nil }, set: { if !$0 { m.error = nil } }
            )
        ) {
            Button("OK") { m.error = nil }
        } message: {
            Text(m.error ?? "")
        }
    }
}

private struct Welcome: View {
    let m: Model
    @Environment(\.colorScheme) private var scheme
    @State private var connecting = false

    private func start(gmail: Bool) {
        if gmail {
            connecting = true
        } else {
            m.finishWelcome(samples: true)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    Spacer(minLength: 28)
                    Artwork.rocket
                        .resizable().scaledToFit()
                        .frame(width: min(165, max(82, proxy.size.height * 0.21)))
                        .shadow(color: .red.opacity(0.2), radius: 17, y: 10)
                        .accessibilityHidden(true)
                    Text("Rocket")
                        .font(.system(size: 52, weight: .bold)).tracking(-1.4)
                        .accessibilityAddTraits(.isHeader)
                    Text("Email that feels like chat.").font(.title3).foregroundStyle(.secondary)
                    Spacer(minLength: 30)
                    let canSignIn = GoogleSignIn.isConfigured
                    Button {
                        start(gmail: canSignIn)
                    } label: {
                        HStack {
                            Text(canSignIn ? "Connect Gmail" : "Try the sample inbox")
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }.font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent).tint(Color(red: 0.85, green: 0.12, blue: 0.21))
                    .buttonBorderShape(.capsule)
                    Button {
                        start(gmail: !canSignIn)
                    } label: {
                        Text(canSignIn ? "Try the sample inbox" : "Gmail setup").fontWeight(.medium).frame(
                            minHeight: 48)
                    }.buttonStyle(.plain).padding(.top, 4)
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 28).padding(.bottom, 32)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background {
            GeometryReader { proxy in
                let width = max(proxy.size.width, min(900, proxy.size.height * 0.86))
                (scheme == .dark ? Artwork.dusk : Artwork.dawn)
                    .resizable().scaledToFit().frame(width: width)
                    .mask(
                        LinearGradient(
                            stops: [.init(color: .white, location: 0.74), .init(color: .clear, location: 1)],
                            startPoint: .top, endPoint: .bottom)
                    )
                    .offset(x: min(0, (proxy.size.width - width) * 0.78))
            }
            .background(Color.paired(0xFFF7F3, 0x191921))
            .ignoresSafeArea()
        }
        .sheet(isPresented: $connecting) {
            NavigationStack {
                ConnectGmail(m: m) { m.finishWelcome(samples: false) }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { connecting = false }
                        }
                    }
            }
        }
    }
}
