import SwiftUI

@main
struct FreeHubStreamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var addons = AddonStore()
    @State private var myList = MyListStore()
    @State private var watching = WatchStore()
    @State private var swipes = SwipeRoutes()   // here, not in the root view, so the menu bar reaches Back and Forward
    @State private var menu = MenuActions()

    init() {
        TorrentEngine.clearCache()   // leftovers from a crash or a killed app; the engine deletes its own after close
        // Joins the DHT now, so the first stream played doesn't also wait for the session to find its way in.
        if UserDefaults.standard.bool(forKey: TorrentSettings.enabledKey) { Task { await TorrentEngine.shared.warm() } }
    }

    var body: some Scene {
        Window("FreeHub", id: "main") {
            RootView()
                .environment(addons)
                .environment(myList)
                .environment(watching)
                .environment(swipes)
                .environment(menu)
                .frame(minWidth: 860, minHeight: 540)
        }
        .commands {
            CommandGroup(after: .textEditing) {
                Button("Find") { menu.findPending = true }
                    .keyboardShortcut("f")
            }
            CommandGroup(before: .toolbar) {
                Button("Back") { swipes.back?() }
                    .keyboardShortcut("[")
                Button("Forward") { swipes.forward?() }
                    .keyboardShortcut("]")
                Divider()
            }
            CommandMenu("Playback") { PlaybackMenu(menu: menu) }
        }
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Quitting mid-film skips the player's own cleanup, so delete everything downloaded here.
    func applicationWillTerminate(_ notification: Notification) { TorrentEngine.clearCache() }
}

/// What the menu bar acts on. The views on screen hand it over, as they hand their swipes to `SwipeRoutes`.
@Observable
final class MenuActions {
    var playback: TorrentPlayback?   // the torrent player on screen, if any
    var findPending = false          // Find was chosen; Browse takes it from here
    var direct = false               // AVKit's player, for a direct stream, is on screen
    @ObservationIgnored private(set) var next: (() -> Void)?
    @ObservationIgnored private(set) var close: (() -> Void)?

    func route(next: (() -> Void)?, close: (() -> Void)?) {
        self.next = next
        self.close = close
    }
}

/// The torrent player's keys. They exist only while it is on screen: a menu item holding Space or an arrow would
/// take those keys from every text field. (AVKit's player, for direct streams, brings its own.)
private struct PlaybackMenu: View {
    let menu: MenuActions

    var body: some View {
        if let playback = menu.playback {
            Button("Play/Pause") { playback.togglePlay() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Back 10 Seconds") { playback.skip(seconds: -10) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Forward 10 Seconds") { playback.skip(seconds: 10) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Next Episode") { menu.next?() }
                .keyboardShortcut("n", modifiers: [])
            Divider()
            Button("Volume Up") { playback.changeVolume(by: 10) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("Volume Down") { playback.changeVolume(by: -10) }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button("Mute") { playback.toggleMute() }
                .keyboardShortcut("m", modifiers: [])
            Divider()
            Button("Full Screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [])
            // Esc: out of full screen first, then out of the player.
            Button("Close Player") { menu.close?() }
                .keyboardShortcut(.escape, modifiers: [])
        } else {
            Button("Play/Pause") {}
                .disabled(true)
            if menu.direct {   // AVKit has its own keys, but none for this
                Button("Next Episode") { menu.next?() }
                    .keyboardShortcut("n", modifiers: [])
            }
        }
    }
}

enum SidebarItem: Hashable {
    case browse, myList, addons
}

/// A stream being played, what it is a stream of, and what to fall back on.
struct Playing: Identifiable {
    var stream: StreamItem
    var route: StreamsRoute
    var alternatives: [StreamItem] = []   // the other streams that play in the app, best first
    var startMs: Int64 = 0                // where this title was left

    var id: UUID { stream.id }
}

struct RootView: View {
    @State private var section: SidebarItem? = .browse
    @State private var path = NavigationPath()   // kept here so it survives the player taking over the window
    @State private var myListPath = NavigationPath()
    @State private var flight = PosterFlight()   // here because pushed pages only inherit what is set above the split view
    @State private var playing: Playing?
    @State private var next: StreamsRoute?       // the episode after the one playing, once the add-ons have said
    @State private var advancing = false
    /// The window as it was when playback started; closing the player puts it back.
    @State private var before: (window: NSWindow, fullScreen: Bool, frame: NSRect)?
    @State private var closing = false
    @State private var playbackError: String?
    @State private var failed: Playing?          // what the error is about
    @State private var offered: Addon?           // from a stremio:// link, waiting for a yes
    @State private var installError: String?
    @AppStorage(TorrentSettings.enabledKey) private var torrentStreaming = false
    @Environment(AddonStore.self) private var store
    @Environment(WatchStore.self) private var watching
    @Environment(SwipeRoutes.self) private var swipes
    @Environment(MenuActions.self) private var menu
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let now = playing {
                // The player takes over the whole window; closing it returns to the stream list.
                player(now)
                    .id(now.id)   // the next episode, or the next stream, is a new player
                    .navigationTitle(now.route.title)
                    .task(id: now.id) {
                        next = nil
                        guard now.route.label != nil else { return }   // a movie has no next
                        next = await store.client.meta(store.enabledAddons, type: now.route.type, id: now.route.item.id)?
                            .route(after: now.route.videoID)
                    }
            } else {
                browser
            }
        }
        .alert("Can't Play This Stream", isPresented: Binding(get: { playbackError != nil }, set: { if !$0 { playbackError = nil } })) {
            if let failed, !failed.alternatives.isEmpty {
                Button("Try Next Stream") { tryNext(after: failed) }
            }
            if let url = failed?.stream.playableURL {
                Button("Open in Browser") { openURL(url) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(playbackError ?? "")
        }
        .onOpenURL { url in
            Task {
                do { offered = try await store.client.fetchAddon(url.absoluteString) }
                catch { installError = error.localizedDescription }
            }
        }
        .alert("Install “\(offered?.manifest.name ?? "")”?", isPresented: Binding(get: { offered != nil }, set: { if !$0 { offered = nil } }),
               presenting: offered) { addon in
            Button("Install") {
                store.add(addon)
                section = .addons
            }
            Button("Cancel", role: .cancel) {}
        } message: { addon in
            Text("From \(URL(string: addon.transportURL)?.host() ?? addon.transportURL). Provides: \(addon.capabilities.joined(separator: ", ")).\n\nAdd-ons are run by third parties and can see what you browse. Only install add-ons you trust.")
        }
        .alert("Couldn't Install Add-on", isPresented: Binding(get: { installError != nil }, set: { if !$0 { installError = nil } })) {
            Button("OK") {}
        } message: {
            Text(installError ?? "")
        }
        .onChange(of: menu.findPending) {
            guard menu.findPending else { return }
            if playing == nil { section = .browse } else { menu.findPending = false }   // Browse has the search field; the player has none
        }
        .onChange(of: playing?.stream.playableURL != nil) { _, direct in menu.direct = direct }
        .onChange(of: section) {
            if section == .addons { swipes.route(back: nil, forward: nil) }   // no pages there for the menu to go back to
        }
    }

    @ViewBuilder private func player(_ now: Playing) -> some View {
        let report: (Int64, Int64) -> Void = { progress(now, $0, $1) }
        let closed: (String?) -> Void = { close(error: $0) }
        let onNext: (() -> Void)? = next == nil ? nil : { advance() }
        if now.stream.playableURL != nil {
            let _ = menu.route(next: onNext, close: nil)   // the torrent player routes its own
            DirectPlayerView(stream: now.stream, startMs: now.startMs, progress: report, onNext: onNext, onClose: closed)
        } else if let ref = now.stream.torrent {
            let onTryNext: (() -> Void)? = now.alternatives.isEmpty ? nil : { tryNext(after: now) }
            TorrentPlayerView(ref: ref, startMs: now.startMs, progress: report, onNext: onNext, onTryNext: onTryNext,
                              onClose: closed)
        }
    }

    private var browser: some View {
        NavigationSplitView {
            List(selection: $section) {
                Label("Browse", systemImage: "play.tv").tag(SidebarItem.browse)
                Label("My List", systemImage: "list.and.film").tag(SidebarItem.myList)
                Label("Add-ons", systemImage: "puzzlepiece.extension").tag(SidebarItem.addons)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // A list of its own, so the row looks like the ones above but is an action, never the selection.
                List {
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Settings (⌘,)")
                }
                .scrollDisabled(true)
                .frame(height: 44)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            Group {
                switch section {
                case .addons: AddonsView()
                case .myList: MyListView(path: $myListPath, play: play)
                default: BrowseView(path: $path, showAddons: { section = .addons }, play: play)
                }
            }
        }
        .overlay { PosterFlightOverlay() }
        .background(SwipeListener(routes: swipes, enabled: section != .addons))   // Add-ons has no pages to swipe between
        .environment(flight)
        .preferredColorScheme(.dark)
    }

    /// The user picked a stream in the browser.
    private func play(_ pick: Playing) {
        PlayTiming.begin()
        before = NSApp.keyWindow.map { ($0, $0.styleMask.contains(.fullScreen), $0.frame) }
        swipes.route(back: nil, forward: nil)   // the pages are gone while the player has the window
        start(pick)
    }

    /// Puts a stream in the player, picking the title up where it was left if this is the episode it was left in.
    private func start(_ pick: Playing) {
        var pick = pick
        pick.startMs = watching[pick.route.item.id].flatMap { $0.route.videoID == pick.route.videoID ? $0.positionMs : nil } ?? 0
        playing = pick
    }

    private func progress(_ now: Playing, _ positionMs: Int64, _ lengthMs: Int64) {
        watching.record(now.route, positionMs: positionMs, lengthMs: lengthMs, next: next)
    }

    /// The failed (or peerless) stream's next best, for the same title.
    private func tryNext(after last: Playing) {
        guard let stream = last.alternatives.first else { return }
        let pick = Playing(stream: stream, route: last.route, alternatives: Array(last.alternatives.dropFirst()))
        if playing == nil { play(pick) } else { start(pick) }
    }

    /// Next episode: asks the add-ons for its streams while this one plays on, then swaps players. It prefers the
    /// same torrent (a season pack) or release group, so the picture and the swarm stay the same.
    private func advance() {
        guard let now = playing, let next, !advancing else { return }
        advancing = true
        Task {
            defer { advancing = false }
            let found = await store.client.streams(store.enabledAddons, type: next.type, id: next.videoID)
                .filter { $0.playsInApp(torrents: torrentStreaming) }.ranked()
            guard playing?.id == now.id else { return }   // closed, or moved on, meanwhile
            guard let stream = found.successor(of: now.stream) ?? found.first else {
                return close(error: "No stream was found for \(next.title).")
            }
            watching.record(next)   // the title is on this episode now, even if its stream never starts
            PlayTiming.begin()
            start(Playing(stream: stream, route: next, alternatives: found.filter { $0.id != stream.id }))
        }
    }

    /// Every way out of the player ends here. The window goes back to how playback found it first, with the player
    /// still in it, so the page underneath is never seen mid-transition or at the player's size.
    private func close(error: String?) {
        guard !closing else { return }
        closing = true
        Task {
            if let before {
                if before.window.styleMask.contains(.fullScreen) != before.fullScreen {
                    let done = NotificationCenter.default.notifications(
                        named: before.fullScreen ? NSWindow.didEnterFullScreenNotification : NSWindow.didExitFullScreenNotification,
                        object: before.window)
                    before.window.toggleFullScreen(nil)
                    let wait = Task { for await _ in done { break } }
                    Task {   // a toggle the system refuses must not leave the player stuck
                        try? await Task.sleep(for: .seconds(3))
                        wait.cancel()
                    }
                    await wait.value
                }
                if !before.fullScreen { before.window.setFrame(before.frame, display: true) }
            }
            failed = error == nil ? nil : playing
            playing = nil
            playbackError = error
            closing = false
        }
    }
}

/// The one setting the streaming flow needs (the iOS app has it under Settings > Torrent Streaming).
struct SettingsView: View {
    @AppStorage(TorrentSettings.enabledKey) private var torrentStreaming = false

    var body: some View {
        Form {
            Section {
                Toggle("Play Torrent Streams", isOn: $torrentStreaming)
            } header: {
                Text("Torrent Streaming")
            } footer: {
                Text(TorrentSettings.disclosure)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .preferredColorScheme(.dark)
    }
}
