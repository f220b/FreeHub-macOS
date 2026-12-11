import SwiftUI

/// Title page: poster, metadata and Play; for series, a season picker and the episode list.
/// The data logic is the iOS view's; the layout is a plain macOS page instead of the iOS drag-up sheet.
struct MetaDetailView: View {
    let preview: MetaItem
    @Environment(AddonStore.self) private var store
    @Environment(MyListStore.self) private var myList
    @Environment(WatchStore.self) private var watching
    @Environment(PosterFlight.self) private var flight
    @State private var meta: MetaItem?
    @State private var loading = true
    @State private var season: Int?
    @State private var wide = false
    @State private var hoveringSave = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Falls back to the catalog preview when no add-on serves full details.
    private var shown: MetaItem { meta ?? preview }
    private var videos: [Video] { shown.sortedVideos }
    private var seasons: [Int] {
        var seen = Set<Int>()
        return videos.compactMap(\.season).filter { seen.insert($0).inserted }
    }
    private var episodes: [Video] { videos.filter { $0.season == season } }

    private var saved: Bool { myList.contains(shown.id) }

    private var details: String {
        // Specials (season 0) are not counted as a season.
        let counts = shown.type == "series" ? [(seasons.filter { $0 != 0 }.count, "Season"), (videos.count, "Episode")] : []
        return ([shown.releaseInfo, shown.imdbRating.flatMap { $0.isEmpty ? nil : "★ \($0)" }, shown.type.capitalized]
            + counts.map { n, unit -> String? in n == 0 ? nil : "\(n) \(unit)\(n == 1 ? "" : "s")" })
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    private var resume: Watched? { watching[shown.id] }
    /// Where the title was left; else the selected season's first episode; movies (or a series whose episodes
    /// haven't loaded) open the title's streams.
    private var playRoute: StreamsRoute {
        resume?.route ?? (episodes.first ?? videos.first).map(shown.route(for:)) ?? shown.route
    }
    /// "Resume S2E5 · 31:20"; "Play S2E6" when the next episode is up; plain "Play" for a title not started.
    private var playLabel: String {
        guard let resume else { return "Play" }
        let episode = resume.route.label.map { " \($0)" } ?? ""
        return resume.positionMs > 0 ? "Resume\(episode) · \(TorrentPlayerView.clock(resume.positionMs))" : "Play\(episode)"
    }

    /// Cinemeta serves 300×450 posters by default; ask for the larger size here.
    /// Other add-ons' URLs don't contain this path and pass through unchanged.
    private var largePosterURL: String? {
        shown.poster?
            .replacingOccurrences(of: "/poster/small/", with: "/poster/large/")
            .replacingOccurrences(of: "/poster/medium/", with: "/poster/large/")
    }

    var body: some View {
        // The info column sits beside the main column when all three fit, and below it when they don't.
        let columns = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
                           : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
        ScrollView {
            HStack(alignment: .top, spacing: 28) {
                PosterImage(url: largePosterURL ?? shown.background, placeholder: flight.cardImage(for: preview.id),
                            loaded: flight.detailLoaded)
                    .frame(width: 330, height: 495)
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                    .opacity(flight.flying?.id == preview.id ? 0 : 1)   // the poster transition is drawing it
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        flight.opened(preview.id, at: $0)
                    }
                    .accessibilityHidden(true)

                columns {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(shown.name)
                            .font(.largeTitle.weight(.bold))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)   // wrap; without this it cuts to one line
                            .accessibilityAddTraits(.isHeader)
                        if !details.isEmpty {
                            Text(details)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    HStack(spacing: 10) {
                        NavigationLink(value: playRoute) {
                            Label(playLabel, systemImage: "play.fill")
                                .monospacedDigit()
                                .padding(.horizontal, 12)
                        }
                        .buttonStyle(.borderedProminent)

                        Button(saved ? "Remove from My List" : "Add to My List", systemImage: saved ? "checkmark" : "plus") {
                            if saved { myList.remove(shown.id) } else { myList.add(shown) }
                        }
                        .labelStyle(.iconOnly)
                        .contentTransition(.symbolEffect(.replace))
                        .help(saved ? "Remove from My List" : "Add to My List")
                        .onHover { hoveringSave = $0 }
                        .overlay {
                            // Accent glow around the border on hover. An overlay, so the button keeps its size;
                            // only its opacity animates, and Reduce Motion leaves it out.
                            Capsule()
                                .stroke(Color.accentColor, lineWidth: 1.5)
                                .shadow(color: .accentColor, radius: 5)
                                .opacity(hoveringSave && !reduceMotion ? 1 : 0)
                                .animation(.easeOut(duration: 0.15), value: hoveringSave)
                                .allowsHitTesting(false)
                        }
                    }
                    .controlSize(.large)

                    if let description = MetaItem.fullestDescription(preview: preview, meta: meta) {
                        Text(description)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)   // always the full text, at any width
                            .frame(maxWidth: 620, alignment: .leading)
                            .textSelection(.enabled)
                    } else if loading {
                        ProgressView().controlSize(.small)
                    }

                    if !seasons.isEmpty { episodesSection }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                infoSection
                }
            }
            .padding(28)
            .frame(maxWidth: 1380, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1020 } action: { wide = $0 }
        .background {
            // Blurred poster behind the whole page, toolbar included, under a dimming layer.
            PosterImage(url: largePosterURL ?? shown.background, cornerRadius: 0)
                .blur(radius: 60, opaque: true)
                .overlay(.background.opacity(0.75))
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
        .navigationTitle(shown.name)
        .task {
            let fetched = await store.client.meta(store.enabledAddons, type: preview.type, id: preview.id)
            // Description, season picker and episodes fade in together instead of popping in on one frame.
            withAnimation(.easeOut(duration: 0.2)) {
                meta = fetched
                loading = false
                season = videos.first { $0.id == resume?.route.videoID }?.season ?? seasons.first   // open on the season being watched
            }
        }
    }

    private var episodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Episodes").font(.title3.weight(.semibold))
                Spacer()
                Picker("Season", selection: $season) {
                    ForEach(seasons, id: \.self) { s in
                        Text(s == 0 ? "Specials" : "Season \(s)").tag(Optional(s))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(episodes) { video in
                        EpisodeRow(video: video, route: shown.route(for: video))
                            .overlay(alignment: .bottom) {
                                if video.id != episodes.last?.id { Divider().padding(.leading, 52) }
                            }
                    }
                }
            }
            // Twelve rows at most; a longer season scrolls inside the list.
            .frame(height: CGFloat(min(episodes.count, 12)) * EpisodeRow.height)
            .id(season)   // a new season starts at the top
            .padding(.vertical, 4)
            .background(.fill.quinary, in: .rect(cornerRadius: 10, style: .continuous))
        }
    }

    private var infoSection: some View {
        let rows = [
            shown.type == "movie" ? ("Director", (shown.director ?? []).joined(separator: ", "))
                                  : ("Status", shown.type == "series" ? shown.status ?? "" : ""),
            ("Starring", (shown.cast ?? []).joined(separator: ", ")),
            ("Country", shown.country ?? ""),
        ].filter { !$0.1.isEmpty }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.0) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.0).font(.callout).foregroundStyle(.secondary)
                    Text(row.1).fixedSize(horizontal: false, vertical: true)   // long cast lists wrap
                }
                .padding(.vertical, 9)
                if row.0 != rows.last?.0 { Divider() }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: wide ? 240 : 620, alignment: .leading)
        .background(.fill.quinary, in: .rect(cornerRadius: 10, style: .continuous))
        .opacity(rows.isEmpty ? 0 : 1)
    }
}

private struct EpisodeRow: View {
    let video: Video
    let route: StreamsRoute
    @State private var hovering = false

    static let height: CGFloat = 32
    private var number: Int { video.episode ?? 0 }

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                Text("\(number)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)
                Text(video.title.isEmpty ? "Episode \(number)" : video.title)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(height: Self.height)
            .padding(.horizontal, 12)
            .background(hovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .padding(.horizontal, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Episode \(number), \(video.title)")
    }
}
