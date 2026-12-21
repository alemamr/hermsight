import HermsightKit
import SwiftUI

@main struct HermsightApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var lock = AppLock()
    @AppStorage(Prefs.hideInSwitcher) private var hide = true
    @AppStorage(Prefs.accent) private var accent = AccentTheme.bronze.rawValue
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    private let app = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.router)
                .environment(app.chats)
                .environment(app.boards)
                .environment(app.automations)
                .environment(app.inbox)
                .environment(app.push)
                .environment(app.outbox)
                .environment(app.pro)
                .environment(app.commands)
                .tint((AccentTheme(rawValue: accent) ?? .bronze).color)
                .preferredColorScheme((AppearanceMode(rawValue: appearance) ?? .system).scheme)
                .onOpenURL { app.open($0) }
                #if DEBUG
                    .task {
                        // For screenshots: the Simulator would ask before following a link.
                        guard let s = ProcessInfo.processInfo.environment["HERMSIGHT_SHOW"], let u = URL(string: s)
                        else { return }
                        try? await Task.sleep(for: .seconds(1))
                        app.open(u)
                    }
                #endif
                .task {
                    RunActivity.cleanUp()
                    await app.launch()
                    await lock.unlock()
                }
                .onChange(of: [lock.locked, lock.enabled && phase != .active, hide && phase != .active], initial: true)
            { _, v in
                if v[0] || v[1] {
                    Shield.shared.show(LockView(lock: lock).tint((AccentTheme(rawValue: accent) ?? .bronze).color))
                } else if v[2] {
                    Shield.shared.show(CoverView().tint((AccentTheme(rawValue: accent) ?? .bronze).color))
                } else {
                    Shield.shared.hide()
                }
            }
            .onChange(of: phase) { _, p in
                switch p {
                case .active:
                    lock.returning()
                    app.becameActive()
                    Task { await lock.unlock() }
                case .background:
                    lock.leaving()
                    app.becameInactive()
                default:
                    app.isActive = false
                    app.browser.cover()
                }
            }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Group {
            switch app.phase {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .welcome: SetupFlow()
            case .ready: MainView()
            }
        }
        .sheet(item: $app.pairing) { PairConfirm(link: $0) }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        @Bindable var app = app
        @Bindable var browser = app.browser
        TabView(selection: $router.tab) {
            Tab("Today", systemImage: "sun.max.fill", value: AppTab.today) { TodayView() }.badge(
                app.inbox.needsYouCount + app.waitingStores.count)
            Tab("Chats", systemImage: "bubble.left.and.bubble.right.fill", value: AppTab.chats) { ChatsView() }
            Tab("Boards", systemImage: "square.grid.2x2.fill", value: AppTab.boards) { BoardsView() }
            Tab("Automations", systemImage: "clock.arrow.2.circlepath", value: AppTab.automations) { AutomationsView() }
            Tab("Settings", systemImage: "gearshape.fill", value: AppTab.settings) { SettingsView() }
        }
        .tabViewStyle(.sidebarAdaptable)
        // The full bar, always. Shrunk on scroll, it stayed as one button on screens that don't scroll and sat
        // over the buttons at the foot of a page.
        .tabBarMinimizeBehavior(.never)
        .overlay(alignment: .top) { BannerOverlay() }
        .overlay(alignment: .bottom) { ToastOverlay() }
        .sheet(isPresented: $app.needsSignIn) { NavigationStack { SignInForm(existing: app.server) } }
        .sheet(isPresented: $app.finishing) { FinishSetup() }
        .sheet(isPresented: $router.fixing) { DoctorView() }
        .sheet(isPresented: $router.playbooks) { PlaybooksSheet() }
        .fullScreenCover(isPresented: $browser.showing) { BrowserLiveView() }
    }
}

struct BannerOverlay: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack {
            if let b = app.banner {
                Button {
                    app.banner = nil
                    if let c = b.chatID {
                        app.openChat(c)
                    } else if let d = b.board {
                        app.openBoard(d)
                    } else if let t = b.today {
                        app.openToday(t)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: b.icon).font(.title3).foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(b.body)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .background(.regularMaterial, in: .rect(cornerRadius: 22))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, 12).padding(.top, 4)
                .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                .gesture(
                    DragGesture(minimumDistance: 10).onEnded { if $0.translation.height < -10 { app.banner = nil } }
                )
                .task(id: b.id) {
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled, app.banner?.id == b.id { app.banner = nil }
                }
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.1), value: app.banner)
    }
}

struct ToastOverlay: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        ZStack {
            if let t = app.toastText {
                HStack(spacing: 14) {
                    Text(t).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                    if let undo = app.toastUndo {
                        Button("Undo") {
                            app.toastText = nil
                            undo()
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 32)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 24).padding(.bottom, 92)
                .transition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toastText)
        .allowsHitTesting(app.toastUndo != nil)
        .onChange(of: app.toastText) { _, t in if let t { AccessibilityNotification.Announcement(t).post() } }
    }
}

/// What the app switcher shows instead of chats and boards.
struct CoverView: View {
    var body: some View { AppMark().frame(maxWidth: .infinity, maxHeight: .infinity).background(.background) }
}

struct LockView: View {
    let lock: AppLock
    var body: some View {
        ZStack {
            Rectangle().fill(.background).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.tint)
                Text("Hermsight is locked").font(.headline)
                if lock.locked {
                    Button("Unlock") { Task { await lock.unlock() } }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                }
            }
        }
    }
}

/// Shown when the live connection is down. Quiet, because everything on screen still works from the cache.
struct ConnectionBar: View {
    @Environment(AppModel.self) private var app
    @State private var show = false
    private var down: Bool { !app.isDemo && app.connection != .online }
    private var barText: String {
        switch app.connection {
        case .connecting: "Connecting"
        case .signInDown: "Your computer isn’t taking sign-ins yet"
        default: "Can’t reach your computer"
        }
    }
    var body: some View {
        ZStack {
            if show && down {
                HStack(spacing: 8) {
                    if app.connection == .connecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: app.connection == .signInDown ? "hourglass" : "wifi.slash")
                    }
                    Text(barText).lineLimit(1)
                    Button("Fix") { app.router.fixing = true }.fontWeight(.semibold).frame(minHeight: 32)
                }
                .font(.footnote)
                .padding(.horizontal, 16).padding(.vertical, 4)
                .glassEffect(.regular, in: .capsule)
                .padding(.vertical, 6)
                .transition(.opacity)
            }
        }
        // Brief reconnects are normal on a phone, more so on the move, and not worth showing.
        .task(id: down) {
            show = false
            if down {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { withAnimation { show = true } }
            }
        }
    }
}
