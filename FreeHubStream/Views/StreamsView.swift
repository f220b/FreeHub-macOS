import AVKit
import Combine
import SwiftUI

/// UserDefaults key for the Torrent Streaming setting (read with @AppStorage). Defaults to off, as on iOS.
enum TorrentSettings {
    static let enabledKey = "torrentStreaming"
    /// What turning it on means, said wherever it can be turned on.
    static let disclosure = "Downloads the video from other people while you watch, and uploads pieces to them. Your IP address is visible to everyone sharing the same file. While this is on, FreeHub joins the BitTorrent network as soon as it opens, before you play anything. The download and the sharing go on for a few minutes after you close the player, then the download is deleted."
}

struct StreamsView: View {
    let route: StreamsRoute
    /// Plays a direct-URL or torrent stream; the root view swaps the window over to the player.
    let play: (Playing) -> Void
    @Environment(AddonStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var streams: [StreamItem]?
    @State private var asking: StreamItem?   // a torrent clicked while torrent streaming is off
    @AppStorage(TorrentSettings.enabledKey) private var torrentStreaming = false

    /// Streams grouped by add-on, keeping the add-on order; best first inside each.
    private var groups: [(String, [StreamItem])] {
        guard let streams else { return [] }
        var order: [String] = []
        var byAddon: [String: [StreamItem]] = [:]
        for s in streams {
            if byAddon[s.addonName] == nil { order.append(s.addonName) }
            byAddon[s.addonName, default: []].append(s)
        }
        return order.map { ($0, byAddon[$0]!.ranked()) }
    }

    var body: some View {
        List {
            ForEach(groups, id: \.0) { group in
                Section(group.0) {
                    ForEach(group.1) { stream in
                        StreamRow(stream: stream, torrentStreaming: torrentStreaming) { open($0) }
                    }
                }
            }
        }
        // The list fades in (0.2 s ease-out) when streams arrive. Only its opacity animates: List's own row
        // insert animations stay off, so rows don't slide in.
        .animation(.easeOut(duration: 0.2)) { $0.opacity(streams == nil ? 0 : 1) }
        .overlay {
            if streams == nil {
                ProgressView("Asking your add-ons…")
            } else if streams?.isEmpty == true {
                ContentUnavailableView("No Streams",
                                       systemImage: "play.slash",
                                       description: Text("None of your add-ons has a stream for this title. Install an add-on that provides streams."))
            }
        }
        .navigationTitle(route.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Reload", systemImage: "arrow.clockwise") {
                    streams = nil
                    Task { await load() }
                }
                .keyboardShortcut("r")
                .help("Ask the add-ons again (⌘R)")
            }
        }
        .task { await load() }
        .alert("Turn On Torrent Streaming?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
               presenting: asking) { stream in
            Button("Turn On and Play") {
                torrentStreaming = true
                open(stream, torrents: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(TorrentSettings.disclosure)
        }
    }

    private func load() async {
        // Shown as each add-on answers; the sections stay in add-on order, so a slow add-on's may arrive above.
        streams = await store.client.streams(store.enabledAddons, type: route.type, id: route.videoID) { streams = $0 }
    }

    private func open(_ stream: StreamItem, torrents: Bool? = nil) {
        let torrents = torrents ?? torrentStreaming
        if stream.playsInApp(torrents: torrents) {
            // What to try if this one fails: the streams listed below it that also play here.
            let below = groups.flatMap(\.1).drop { $0.id != stream.id }.dropFirst()
            play(Playing(stream: stream, route: route, alternatives: below.filter { $0.playsInApp(torrents: torrents) }))
        } else if let link = stream.externalLink {
            openURL(link)
        } else if stream.torrent != nil {
            asking = stream
        }
    }
}

private struct StreamRow: View {
    let stream: StreamItem
    let torrentStreaming: Bool
    let action: (StreamItem) -> Void

    private var isTorrent: Bool { stream.playableURL == nil && stream.externalLink == nil && stream.torrent != nil }
    private var opensOutside: Bool { stream.playableURL == nil && stream.externalLink != nil }
    private var canPlay: Bool { stream.playableURL != nil || stream.externalLink != nil || isTorrent }
    private var playsHere: Bool { stream.playsInApp(torrents: torrentStreaming) }

    /// The file's name when the add-on gives one, else the first line of what it wrote.
    private var title: String {
        stream.filename ?? stream.description?.split(separator: "\n").first.map(String.init) ?? stream.name ?? stream.addonName
    }
    /// The add-on's own label ("Torrentio 4k DV") and what a click does.
    private var detail: String {
        let kind = isTorrent ? (torrentStreaming ? "Torrent" : "Torrent · click to turn on Torrent Streaming")
            : opensOutside ? "Opens outside FreeHub" : canPlay ? nil : "Can't be played in FreeHub"
        return [stream.name?.replacingOccurrences(of: "\n", with: " "), kind].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button { action(stream) } label: {
            HStack(spacing: 14) {
                Image(systemName: !canPlay ? "nosign" : opensOutside ? "arrow.up.forward.app.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(playsHere ? Color.accentColor : .secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                // Three fixed columns, so quality, size and seeders line up down the list.
                Group {
                    Text(stream.quality.map { "\($0)p" } ?? "")
                        .fontWeight(.semibold)
                        .frame(width: 56, alignment: .trailing)
                    Text(stream.size ?? "")
                        .frame(width: 72, alignment: .trailing)
                    Label(stream.seeders.map(String.init) ?? "", systemImage: "person.2.fill")
                        .opacity(stream.seeders == nil ? 0 : 1)
                        .frame(width: 72, alignment: .trailing)
                        .accessibilityLabel(stream.seeders.map { "\($0) seeders" } ?? "")
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canPlay)
        .help([stream.name, stream.description].compactMap { $0 }.joined(separator: "\n"))   // everything the add-on wrote
    }
}

/// AVKit's player for direct http(s) streams, which brings native controls, full screen, keyboard shortcuts
/// and Picture in Picture. Closes itself when playback ends or fails.
struct DirectPlayerView: View {
    let startMs: Int64
    let progress: (Int64, Int64) -> Void
    let onNext: (() -> Void)?        // plays the next episode; nil when there is none, or it isn't known yet
    let onClose: (String?) -> Void
    @State private var player: AVPlayer
    @State private var nearEnd = false      // the last minute and a half, as in the torrent player
    @State private var fullScreen = false
    @State private var closeShown = false   // full screen only: the Back that stands in for the toolbar's Close
    @State private var moved = 0

    init(stream: StreamItem, startMs: Int64 = 0, progress: @escaping (Int64, Int64) -> Void = { _, _ in },
         onNext: (() -> Void)? = nil, onClose: @escaping (String?) -> Void) {
        self.startMs = startMs
        self.progress = progress
        self.onNext = onNext
        self.onClose = onClose
        // Some add-ons need request headers (behaviorHints.proxyHeaders) for playback.
        let options: [String: Any]? = stream.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": stream.headers]
        let item = stream.playableURL.map { AVPlayerItem(asset: AVURLAsset(url: $0, options: options)) }
        _player = State(initialValue: AVPlayer(playerItem: item))
    }

    var body: some View {
        PlayerSurface(player: player)
            .ignoresSafeArea()
            .background(.black)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button("Close", systemImage: "chevron.backward") { onClose(nil) }
                        .help("Stop playing")
                }
            }
            .toolbar(fullScreen ? .hidden : .automatic, for: .windowToolbar)
            .background(FullScreenChrome(isFullScreen: $fullScreen, activity: activity))
            // Shown by mouse movement, a click, a scroll or a key press and hidden after 5 s of none, unless paused.
            // AVKit's own controls keep their own timing, which it doesn't expose.
            .overlay {
                PlayerBackButton(help: "Stop playing") { onClose(nil) }
                    .opacity(fullScreen && closeShown ? 1 : 0)
                    .allowsHitTesting(fullScreen && closeShown)
                    .animation(.easeOut(duration: 0.2), value: closeShown)
                if let onNext, nearEnd {
                    Button("Next Episode", systemImage: "forward.end.fill", action: onNext)
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .padding(.trailing, 28)
                        .padding(.bottom, 170)   // clear of AVKit's controls, and where the torrent player has it
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .transition(.opacity)
                }
            }
            .onContinuousHover { phase in
                guard case .active = phase else { return }
                activity()
            }
            .task(id: moved) {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, player.rate != 0 { closeShown = false }
            }
            .onAppear {
                if startMs > 0 { player.seek(to: CMTime(value: startMs, timescale: 1000)) }
                player.play()
            }
            // Every five seconds, where it has got to, for resuming later (as the torrent player reports).
            .task {
                while (try? await Task.sleep(for: .seconds(5))) != nil {
                    guard let length = player.currentItem?.duration.seconds, length.isFinite, length > 0 else { continue }
                    progress(Int64(player.currentTime().seconds * 1000), Int64(length * 1000))
                    // ponytail: checked on this 5 s tick, so the button can lag a seek by that long; a periodic time observer if it matters
                    withAnimation(.easeOut(duration: 0.2)) { nearEnd = length - player.currentTime().seconds < 90 }
                }
            }
            .onDisappear { player.pause() }
            // AVPlayer can't play MKV and some codecs; report it instead of showing a black screen.
            .onReceive(player.publisher(for: \.currentItem?.status).receive(on: RunLoop.main)) { status in
                if status == .failed {
                    onClose(player.currentItem?.error?.localizedDescription ?? "The stream format isn't supported.")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)) { _ in
                onClose(nil)
            }
    }

    private func activity() {
        closeShown = true
        moved += 1
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}
