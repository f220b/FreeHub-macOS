import AppKit
import SwiftUI
import VLCKit

/// Plays a torrent stream: `TorrentEngine` downloads, `LocalStreamServer` serves it on loopback, VLCKit plays it.
/// VLC handles what AVKit can't (MKV, HEVC, DTS/AC3, embedded subtitles); VLCKit has no controls, so they're drawn here.
struct TorrentPlayerView: View {
    let ref: TorrentRef
    var startMs: Int64 = 0           // where to pick up from
    /// Hears the position and length every few seconds of playback, so the title can be resumed later.
    var progress: (Int64, Int64) -> Void = { _, _ in }
    var onNext: (() -> Void)?        // plays the next episode; nil when there is none, or it isn't known yet
    var onTryNext: (() -> Void)?     // gives up on this stream for the next best; nil when there is no other
    /// Called once when the player should close: nil when the user closed it or the video ended, else the error.
    let onClose: (String?) -> Void

    @State private var playback = TorrentPlayback()
    @State private var controlsVisible = true
    @State private var scrub: Double?        // 0...1 while the user drags the scrubber
    @State private var interaction = 0       // bumped on every mouse move, click, scroll or key press; restarts the auto-hide timer
    @State private var menuOpen = false      // a menu from the controls is open
    @State private var showWaiting = true    // the spinner as shown: lags playback.isWaiting (see the task below)
    @State private var awake: (any NSObjectProtocol)?
    @State private var fullScreen = false
    @Environment(MenuActions.self) private var menu

    /// The last minute and a half, where the credits usually are.
    private var nearEnd: Bool { playback.lengthMs > 0 && playback.lengthMs - playback.timeMs < 90_000 }
    /// Ten seconds in and still nobody to download from: time to offer another stream.
    private var slow: Bool {
        playback.phase == .connecting && playback.waited >= 10 && (playback.status?.peers ?? playback.peers) == 0
    }

    private var controlsShown: Bool {
        controlsVisible || scrub != nil || playback.pausedByUser || playback.phase == .connecting
    }

    var body: some View {
        let _ = menu.route(next: onNext, close: { if fullScreen { toggleFullScreen() } else { onClose(nil) } })
        ZStack {
            Color.black
            VideoSurface(playback: playback)

            // Clicks go here, not to the video: VLC's video view would take them itself.
            Color.clear
                .contentShape(.rect)
                .onTapGesture(count: 2) { toggleFullScreen() }
                .onTapGesture { playback.togglePlay() }

            controls
                .opacity(controlsShown ? 1 : 0)
                .allowsHitTesting(controlsShown)

            // Full screen only (the toolbar and its Close are gone); shown and hidden with the controls.
            PlayerBackButton(help: "Stop and delete the download") { onClose(nil) }
                .opacity(fullScreen && controlsShown ? 1 : 0)
                .allowsHitTesting(fullScreen && controlsShown)

            if let onNext, nearEnd {
                Button("Next Episode", systemImage: "forward.end.fill", action: onNext)
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .padding(.trailing, 28)
                    .padding(.bottom, 170)   // clear of the controls panel
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.opacity)
            }

            waiting
                .opacity(showWaiting ? 1 : 0)
                .allowsHitTesting(showWaiting && slow)
        }
        .animation(.easeOut(duration: 0.2), value: nearEnd)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Close", systemImage: "chevron.backward") { onClose(nil) }
                    .help("Stop and delete the download")
            }
        }
        .toolbar(fullScreen ? .hidden : .automatic, for: .windowToolbar)
        .background(FullScreenChrome(isFullScreen: $fullScreen, activity: activity))
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            activity()
        }
        // An open menu runs its own event loop, so nothing above hears the mouse until it closes.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuOpen = false
            touched()
        }
        .task { await playback.run(ref, startMs: startMs, progress: progress) }
        .onAppear { menu.playback = playback }
        .onDisappear { if menu.playback === playback { menu.playback = nil } }
        // Spinner timing: "Connecting" shows at once; a mid-play stall only after 0.5 s, so short hiccups never
        // flash. Fades in 0.2 s, out 0.15 s (exit faster than enter), ease-out, opacity only.
        .task(id: playback.isWaiting) {
            if playback.isWaiting {
                if playback.phase != .connecting { try? await Task.sleep(for: .milliseconds(500)) }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { showWaiting = true }
            } else {
                withAnimation(.easeOut(duration: 0.15)) { showWaiting = false }
            }
        }
        .task(id: [interaction, playback.phase == .playing ? 1 : 0]) {   // re-arm on activity and when frames start
            try? await Task.sleep(for: .seconds(5))
            // VLC reports isPlaying as soon as play() is called, so also require the playing phase.
            if !Task.isCancelled, playback.phase == .playing, playback.isPlaying, scrub == nil, !menuOpen {
                setControls(false)
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
        .onChange(of: playback.phase) { _, phase in
            switch phase {
            case .failed(let message): onClose(message)
            case .ended: onClose(nil)
            default: break
            }
        }
        // The Mac's display must not sleep mid-film (the iOS app sets isIdleTimerDisabled here).
        .onAppear {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated],
                                                          reason: "Playing video")
        }
        .onDisappear { if let awake { ProcessInfo.processInfo.endActivity(awake) } }
    }

    // MARK: Controls

    /// One floating panel at the bottom, like QuickTime's: volume, transport and tracks over the scrubber.
    private var controls: some View {
        VStack(spacing: 8) {
            ZStack {
                HStack(spacing: 8) {
                    Image(systemName: playback.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Slider(value: $playback.volume, in: 0...100)
                        .controlSize(.small)
                        .frame(width: 90)
                        .accessibilityLabel("Volume")
                    Spacer()
                    audioMenu
                    subtitlesMenu
                }
                transport
            }

            HStack(spacing: 10) {
                Text(Self.clock(shownTime))
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { scrub ?? playback.fraction }, set: { scrub = $0 }), in: 0...1) { editing in
                        if !editing, let target = scrub {
                            playback.seek(fraction: target)
                            scrub = nil
                        }
                        touched()
                    }
                    .disabled(playback.lengthMs == 0)
                    .accessibilityLabel("Playback position")
                    .accessibilityValue(Self.clock(shownTime))
                    DownloadedBar(have: playback.status?.have ?? [])
                }
                Text("-" + Self.clock(max(0, playback.lengthMs - shownTime)))
            }
            .font(.callout.monospacedDigit())

            Text(playback.status.map(Self.statusLine) ?? waitingText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .buttonStyle(PressableSymbolStyle())
        .tint(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 1240)
        .glassEffect(in: .rect(cornerRadius: 22))
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private var audioMenu: some View {
        Menu {
            Picker("Audio", selection: Binding(
                get: { playback.audioTracks.first(where: \.selected)?.id },
                set: { if let id = $0 { playback.selectAudio(id) } })) {
                ForEach(playback.audioTracks) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "waveform")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(playback.audioTracks.isEmpty)
        .help("Audio")
        .accessibilityLabel("Audio")
    }

    private var subtitlesMenu: some View {
        Menu {
            Picker("Subtitles", selection: Binding(
                get: { playback.textTracks.first(where: \.selected)?.id },
                set: { playback.selectSubtitles($0) })) {
                Text("Off").tag(Int?.none)
                ForEach(playback.textTracks) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "captions.bubble")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Subtitles")
        .accessibilityLabel("Subtitles")
    }

    private var transport: some View {
        HStack(spacing: 14) {
            Button { playback.skip(seconds: -10); touched() } label: { Image(systemName: "gobackward.10") }
                .help("Back 10 seconds (←)")
                .accessibilityLabel("Back 10 seconds")
            Button { playback.togglePlay(); touched() } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title)
                    .contentTransition(.symbolEffect(.replace))
            }
            .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            Button { playback.skip(seconds: 10); touched() } label: { Image(systemName: "goforward.10") }
                .help("Forward 10 seconds (→)")
                .accessibilityLabel("Forward 10 seconds")
            if let onNext {
                Button(action: onNext) { Image(systemName: "forward.end.fill") }
                    .help("Next episode (N)")
                    .accessibilityLabel("Next episode")
            }
        }
        .font(.title3)
        .disabled(playback.lengthMs == 0)
    }

    /// Spinner and swarm status while connecting or waiting for pieces. Visible even when controls are hidden.
    private var waiting: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(waitingText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if slow, let onTryNext {
                Button("Try Next Stream", action: onTryNext)
                    .buttonStyle(.glass)
                    .transition(.opacity)
            }
        }
        .padding(24)
        .animation(.easeOut(duration: 0.2), value: slow)
    }

    /// What the wait is for and how long it has been: peers first, then the file list, then the first pieces.
    private var waitingText: String {
        let waited = playback.phase == .connecting ? " · \(playback.waited) s" : ""
        if let status = playback.status { return "Buffering · \(Self.statusLine(status))\(waited)" }
        let peers = playback.peers
        return (peers == 0 ? "Finding peers…" : "Getting the file list from \(peers == 1 ? "1 peer" : "\(peers) peers")…") + waited
    }

    private var shownTime: Int64 { scrub.map { Int64($0 * Double(playback.lengthMs)) } ?? playback.timeMs }

    private func touched() { interaction += 1 }

    /// Mouse movement, a click, a scroll or a key press in the player: shows the controls and restarts their timer.
    private func activity() {
        if controlsVisible { touched() } else { setControls(true) }
    }

    private func setControls(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible = visible }
        touched()
    }

    private func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }

    /// Read-ahead buffer filled, peers, download speed.
    static func statusLine(_ s: TorrentStatus) -> String {
        "Buffer \(Int(s.buffered * 100))% · \(peersLine(s))"
    }

    static func peersLine(_ s: TorrentStatus) -> String {
        let peers = s.peers == 1 ? "1 peer" : "\(s.peers) peers"
        return "\(peers) · \(Int64(s.downloadRate).formatted(.byteCount(style: .file, spellsOutZero: false)))/s"
    }

    static func clock(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Transport symbols: pointer-sized targets and a subtle press scale.
private struct PressableSymbolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 36, height: 32)
            .contentShape(.rect)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(duration: 0.2, bounce: 0), value: configuration.isPressed)
    }
}

/// Which parts of the file are on disk, drawn under the scrubber. The file is laid out by bytes and the scrubber
/// by time; the two track each other closely enough to show where a seek will play at once.
private struct DownloadedBar: View {
    let have: [Bool]

    var body: some View {
        Canvas { context, size in
            let width = size.width / CGFloat(max(have.count, 1))
            for (i, on) in have.enumerated() where on {
                context.fill(Path(CGRect(x: CGFloat(i) * width, y: 0, width: width + 0.5, height: size.height)),
                             with: .color(.white.opacity(0.6)))
            }
        }
        .frame(height: 3)
        .background(.white.opacity(0.12))
        .clipShape(.capsule)
        .padding(.horizontal, 2)
        .accessibilityHidden(true)
    }
}

/// Full screen's way out, at the top-left corner over the video. The notch is at the top centre, and a full-screen
/// window starts below it.
struct PlayerBackButton: View {
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "chevron.backward") }
            .buttonStyle(PressableSymbolStyle())
            .glassEffect(in: .circle)
            .help(help)
            .accessibilityLabel("Back")
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Model

/// Owns one torrent playback: engine + loopback server + VLC player. Polls VLC (4 Hz) instead of using its
/// delegate, which keeps all state on the main actor.
@Observable
final class TorrentPlayback {
    enum Phase: Equatable { case connecting, playing, ended, failed(String) }
    struct Track: Identifiable, Equatable { let id: Int; let name: String; let selected: Bool }

    let player = VLCMediaPlayer()
    private(set) var phase = Phase.connecting
    private(set) var status: TorrentStatus?
    private(set) var timeMs: Int64 = 0
    private(set) var lengthMs: Int64 = 0
    private(set) var isPlaying = false
    private(set) var isStalled = false            // should be playing, but the playhead hasn't moved for 1 s
    private(set) var pausedByUser = false
    private(set) var audioTracks: [Track] = []
    private(set) var textTracks: [Track] = []
    private(set) var peers = 0                    // while connecting, before `status` exists
    private(set) var waited = 0                   // whole seconds spent connecting so far
    /// 0...100, kept between plays. Applied again when playback starts: VLC has no audio output to set it on before that.
    var volume = UserDefaults.standard.object(forKey: "volume") as? Double ?? 100 {
        didSet {
            player.audio?.volume = Int32(volume)
            UserDefaults.standard.set(volume, forKey: "volume")
        }
    }
    @ObservationIgnored private var unmuted = 100.0   // what Mute goes back to

    @ObservationIgnored private var lastAdvance = ContinuousClock.now

    var isWaiting: Bool { phase == .connecting || isStalled }
    var fraction: Double { lengthMs > 0 ? min(1, Double(timeMs) / Double(lengthMs)) : 0 }

    /// Runs until the view's task is cancelled or playback fails/ends; always cleans up the download.
    /// `progress` hears the position and length every five seconds of playback.
    func run(_ ref: TorrentRef, startMs: Int64 = 0, progress: (Int64, Int64) -> Void = { _, _ in }) async {
        var file: TorrentFile?
        var server: LocalStreamServer?
        let started = ContinuousClock.now
        // `open` returns only once the file list is in: until then, this is what the waiting text has to show.
        let watch = Task {
            while !Task.isCancelled {
                peers = await TorrentEngine.shared.peers(ref.infoHash) ?? 0
                waited = Int((ContinuousClock.now - started) / .seconds(1))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { watch.cancel() }
        do {
            let opened = try await TorrentEngine.shared.open(ref)
            watch.cancel()
            file = opened
            try Task.checkCancellation()
            server = try LocalStreamServer(file: opened)
            let url = try await server!.start()
            let media = VLCMedia(url: url)
            if startMs > 0 { media?.addOption(":start-time=\(startMs / 1000)") }   // seconds
            // How much VLC buffers before it shows a frame. 1000 ms is VLC's documented default, set here so it is
            // known and can be tuned against the play timings: `defaults write com.parthsarthi.FreeHubStream networkCachingMs 300`.
            // `integer(forKey:)` because `defaults write` stores a string unless given `-int`.
            let set = UserDefaults.standard.integer(forKey: "networkCachingMs")
            let caching = set > 0 ? set : 1000
            media?.addOption(":network-caching=\(caching)")
            PlayTiming.note("network-caching \(caching) ms")
            player.media = media
            player.play()
            status = await TorrentEngine.shared.status(opened)
            for tick in 1... {
                try await Task.sleep(for: .milliseconds(250))
                poll()
                if phase == .connecting { waited = Int((ContinuousClock.now - started) / .seconds(1)) }
                if tick % 4 == 0 {
                    let now = await TorrentEngine.shared.status(opened)
                    status = now
                    if phase == .connecting { PlayTiming.note("peers \(now.peers) of \(now.knownPeers) known, \(now.downloadRate / 1024) KB/s; \(now.swarm)") }
                }
                if tick % 20 == 0, phase == .playing, lengthMs > 0 { progress(timeMs, lengthMs) }
                guard phase == .connecting || phase == .playing else { break }
            }
        } catch is CancellationError {
        } catch {
            phase = .failed(error.localizedDescription)
        }
        player.stop()
        server?.stop()
        if let file { await TorrentEngine.shared.close(file) }
    }

    private func poll() {
        let state = player.state
        let time = Int64(player.time.intValue)
        if time != timeMs { lastAdvance = .now; timeMs = time }
        let length = Int64(player.media?.length.intValue ?? 0)
        if length != lengthMs { lengthMs = length }
        if isPlaying != player.isPlaying { isPlaying = player.isPlaying }
        let stalled = !pausedByUser && (state == .opening || ContinuousClock.now - lastAdvance > .seconds(1))
        if stalled != isStalled { isStalled = stalled }

        switch state {
        case .playing where phase == .connecting:
            phase = .playing
            PlayTiming.mark("playing")
            player.audio?.volume = Int32(volume)
        case .error: phase = .failed("This video couldn't be played.")
        case .stopped where timeMs > 0: phase = .ended
        default: break
        }

        let audio = player.audioTracks.enumerated().map { Track(id: $0.offset, name: $0.element.trackName, selected: $0.element.isSelected) }
        if audio != audioTracks { audioTracks = audio }
        let text = player.textTracks.enumerated().map { Track(id: $0.offset, name: $0.element.trackName, selected: $0.element.isSelected) }
        if text != textTracks { textTracks = text }
    }

    func togglePlay() {
        guard lengthMs > 0 else { return }   // nothing to pause while it is still connecting
        if player.isPlaying {
            player.pause()
            pausedByUser = true
        } else {
            player.play()
            pausedByUser = false
            lastAdvance = .now
        }
        isPlaying = !pausedByUser
    }

    func seek(fraction: Double) {
        guard lengthMs > 0 else { return }
        player.position = min(max(fraction, 0), 1)
        timeMs = Int64(fraction * Double(lengthMs))   // show the target right away; the next poll confirms
        lastAdvance = .now
    }

    func changeVolume(by delta: Double) { volume = min(100, max(0, volume + delta)) }

    func toggleMute() {
        if volume > 0 {
            unmuted = volume
            volume = 0
        } else {
            volume = unmuted
        }
    }

    func skip(seconds: Int) {
        guard lengthMs > 0 else { return }
        seek(fraction: Double(timeMs + Int64(seconds) * 1000) / Double(lengthMs))
    }

    func selectAudio(_ index: Int) {
        guard player.audioTracks.indices.contains(index) else { return }
        player.audioTracks[index].isSelectedExclusively = true
    }

    func selectSubtitles(_ index: Int?) {
        guard let index, player.textTracks.indices.contains(index) else { return player.deselectAllTextTracks() }
        player.textTracks[index].isSelectedExclusively = true
    }
}

// MARK: - Video surface

/// VLC draws into this view.
private struct VideoSurface: NSViewRepresentable {
    let playback: TorrentPlayback

    func makeNSView(context: Context) -> VLCVideoView {
        let view = VLCVideoView()
        playback.player.drawable = view
        return view
    }

    func updateNSView(_ nsView: VLCVideoView, context: Context) {}
}

// MARK: - Full screen

/// Reports whether the player's window is full screen, however it got there, and while it is leaves nothing in the
/// title bar to drop down with the menu bar: full screen is the video and the player's own controls. Leaving full
/// screen, or the player, puts the title bar back as it was. Also reports every click, scroll and key press in the
/// window, which SwiftUI's hover doesn't see.
struct FullScreenChrome: NSViewRepresentable {
    @Binding var isFullScreen: Bool
    let activity: () -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ tracker: Tracker, context: Context) {
        tracker.changed = { isFullScreen = $0 }
        tracker.activity = activity
    }

    final class Tracker: NSView {
        var changed: (Bool) -> Void = { _ in }
        var activity: () -> Void = {}
        private var monitor: Any?
        private var observers: [any NSObjectProtocol] = []
        private var before: (title: NSWindow.TitleVisibility, transparent: Bool)?
        /// In full screen the title bar is a window of its own over the top of the video. Emptied here it shows
        /// nothing, but would still take every click there, the back button's included.
        private var titleBar: NSWindow? {
            let bar = window?.standardWindowButton(.closeButton)?.window
            return bar === window ? nil : bar
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            set(false)
        }

        override func viewDidMoveToWindow() {
            guard let window else { return }
            observers = [(NSWindow.willEnterFullScreenNotification, true), (NSWindow.willExitFullScreenNotification, false)].map { name, on in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.set(on) }
                }
            }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.titleBar?.ignoresMouseEvents = true }   // it only exists once the transition is over
            })
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                if let self, event.window === self.window { self.activity() }
                return event
            }
            set(window.styleMask.contains(.fullScreen))
        }

        private func set(_ on: Bool) {
            guard let window, on != (before != nil) else { return }
            if on { before = (window.titleVisibility, window.titlebarAppearsTransparent) }
            window.titleVisibility = on ? .hidden : before!.title
            window.titlebarAppearsTransparent = on ? true : before!.transparent
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = on
            }
            titleBar?.ignoresMouseEvents = on
            if !on { before = nil }
            Task { changed(on) }   // not during the view update this may be called from
        }
    }
}
