import SwiftUI

private struct Board: Identifiable, Hashable {
    let addon: Addon
    let catalog: CatalogDef
    var id: String { "\(addon.id)|\(catalog.type)|\(catalog.id)" }
}

/// Catalog rows from the enabled add-ons, and search across their searchable catalogs.
struct BrowseView: View {
    @Environment(AddonStore.self) private var store
    @Environment(SwipeRoutes.self) private var swipes
    @Environment(WatchStore.self) private var watching
    @Environment(MenuActions.self) private var menu
    @Binding var path: NavigationPath
    let showAddons: () -> Void
    let play: (Playing) -> Void
    @State private var query = ""
    @State private var searching = false
    @State private var results: [MetaItem]?
    @State private var resultsFor = ""        // the query `results` answers; behind `query` while a search runs
    @State private var unanswered: [String] = []   // add-ons that failed the last search
    @State private var searchAgain = 0
    @State private var filter = SearchFilter()
    @State private var sort = SearchSort.relevance
    @State private var showingFilters = false
    @State private var countryOpened = false   // the Country filter has been asked for, for these results
    @State private var detailsProgress: Double?   // share of the details fetched, while they load
    @State private var left: [Left] = []   // what Back has left, most recent last, for Forward to reopen

    /// A place Back leaves: a pushed page (as the whole path that showed it) or the search results for a query.
    private enum Left: Equatable {
        case page(NavigationPath)
        case search(String)
    }

    private var boards: [Board] {
        store.enabledAddons.flatMap { addon in
            addon.manifest.catalogs.filter { !$0.requiresExtra }.map { Board(addon: addon, catalog: $0) }
        }
    }

    /// The results with rating and country filled in from the details fetched so far.
    private var known: [MetaItem] {
        (results ?? []).map { item in
            guard let meta = store.details["\(item.type):\(item.id)"] else { return item }
            var item = item
            item.imdbRating = item.imdbRating ?? meta.imdbRating
            item.country = item.country ?? meta.country
            return item
        }
    }
    /// Rating and country come from each result's full meta, fetched once a filter or sort order first asks.
    private var wantsDetails: Bool { countryOpened || !filter.ratings.isEmpty || sort.needsRating }

    var body: some View {
        let _ = swipes.route(back: back, forward: forward)
        NavigationStack(path: $path) {
            content
                .navigationTitle(query.isEmpty ? "Browse" : "")
                .searchable(text: $query, isPresented: $searching, prompt: "Movies & series")
                .toolbar {
                    if !query.isEmpty {
                        ToolbarItem(placement: .navigation) {
                            Button("Back to Browse", systemImage: "chevron.backward", action: exitSearch)
                                .help("Back to Browse")
                        }
                    }
                    if results?.isEmpty == false {
                        ToolbarItemGroup {
                            filterButton
                            sortMenu
                        }
                    }
                }
                .task(id: [query, String(searchAgain)]) { await search() }
                // Find (⌘F): `initial` because Browse may only just have been put on screen for it.
                .onChange(of: menu.findPending, initial: true) {
                    guard menu.findPending else { return }
                    menu.findPending = false
                    path = NavigationPath()   // the search field lives on the root page
                    searching = true
                }
                .task(id: wantsDetails ? results : nil) { await loadDetails() }
                .onChange(of: query) {
                    filter = SearchFilter()
                    countryOpened = false
                    if query.isEmpty { sort = .relevance }
                    if left.last == .search(query) { left.removeLast() } else if !query.isEmpty { left.removeAll() }
                }
                .onChange(of: path) { old, new in
                    if left.last == .page(new) {
                        left.removeLast()              // Forward put this page back
                    } else if new.count < old.count {
                        left.append(.page(old))        // Back, by swipe or by the toolbar button
                    } else {
                        left.removeAll()               // somewhere new: nothing to go forward to
                    }
                }
                .watchDestinations(play: play)
        }
        .posterFlight(depth: path.count)
    }

    /// What the toolbar's back button would do here: pop a page, or leave the search results; nil on plain Browse.
    private var back: (() -> Void)? {
        if !path.isEmpty { return { path.removeLast() } }
        return query.isEmpty ? nil : { exitSearch() }
    }

    private var forward: (() -> Void)? {
        switch left.last {
        case .page(let page): return { path = page }
        case .search(let text): return { query = text; searching = true }
        case nil: return nil
        }
    }

    private func exitSearch() {
        left.append(.search(query))
        query = ""
        searching = false
    }

    @ViewBuilder private var content: some View {
        if store.enabledAddons.isEmpty {
            ContentUnavailableView {
                Label("No Add-ons", systemImage: "puzzlepiece.extension")
            } description: {
                Text("Install Stremio-compatible add-ons to browse catalogs and play streams right here.")
            } actions: {
                Button("Manage Add-ons", action: showAddons)
                    .buttonStyle(.borderedProminent)
            }
        } else if !query.isEmpty {
            SearchResults(results: results, shown: sort.apply(known.filter(filter.matches)), query: resultsFor,
                          stale: resultsFor != query.trimmingCharacters(in: .whitespaces), unanswered: unanswered,
                          detailsProgress: detailsProgress, retry: { searchAgain += 1 }) { filter = SearchFilter() }
        } else if boards.isEmpty {
            ContentUnavailableView {
                Label("No Catalogs", systemImage: "rectangle.stack")
            } description: {
                Text("Your add-ons only provide streams. Add a catalog add-on to browse movies and series.")
            } actions: {
                Button("Manage Add-ons", action: showAddons)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if !watching.items.isEmpty { ContinueRow() }
                    ForEach(boards) { CatalogRow(board: $0) }
                }
                .padding(.vertical, 16)
            }
        }
    }

    /// A popover, not a menu: a menu closes on every click, can't say when its Country submenu opens, and can't
    /// show progress.
    private var filterButton: some View {
        Button("Filter", systemImage: filter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
            showingFilters.toggle()
        }
        .foregroundStyle(filter.isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .help(filter.isActive ? "Filter (On)" : "Filter")
        .popover(isPresented: $showingFilters, arrowEdge: .bottom) {
            Form {
                Section("Type") {
                    ForEach(Set(known.map(\.type)).sorted(), id: \.self) { type in
                        Toggle(type.capitalized, isOn: $filter.types[contains: type])
                    }
                }
                Section("IMDb Rating") {
                    ForEach(RatingBucket.allCases, id: \.self) { bucket in
                        Toggle(bucket.rawValue, isOn: $filter.ratings[contains: bucket])
                    }
                }
                Section {
                    Picker("Year", selection: $filter.year) {
                        Text("Any").tag(Int?.none)
                        ForEach(Set(known.compactMap(\.year)).sorted(by: >), id: \.self) { Text(String($0)).tag(Optional($0)) }
                    }
                    if countryOpened {
                        Picker("Country", selection: $filter.country) {
                            Text("Any").tag(String?.none)
                            ForEach(Set(known.flatMap(\.countries)).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .disabled(detailsProgress != nil)
                    } else {
                        // Countries come from each result's full meta, so they are fetched only once asked for.
                        LabeledContent("Country") {
                            Button("Choose…") { countryOpened = true }
                        }
                    }
                    if let detailsProgress {
                        ProgressView(value: detailsProgress) { Text("Loading ratings and countries…") }
                    }
                }
                Section {
                    Button("Clear Filters") { filter = SearchFilter() }
                        .disabled(!filter.isActive)
                }
            }
            .formStyle(.grouped)
            .frame(width: 300, height: 470)
        }
    }

    private var sortMenu: some View {
        Menu("Sort By", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: $sort) {
                ForEach(SearchSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .help("Sort By")
    }

    private func loadDetails() async {
        guard wantsDetails, let results else { detailsProgress = nil; return }
        detailsProgress = 0
        await store.loadDetails(for: results) { done, total in detailsProgress = Double(done) / Double(total) }
        if !Task.isCancelled { detailsProgress = nil }
    }

    /// Debounced: `task(id:)` cancels the previous run on every keystroke.
    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = nil; resultsFor = ""; return }
        // The last results stay up (dimmed) until these arrive: no spinner flashing on every keystroke.
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        let answer = await store.client.search(store.enabledAddons, query: q)
        guard !Task.isCancelled else { return }
        (results, unanswered, resultsFor) = (answer.found, answer.failed, q)
    }
}

extension View {
    /// The pages behind any poster: the title's details, then its streams.
    func watchDestinations(play: @escaping (Playing) -> Void) -> some View {
        navigationDestination(for: MetaItem.self) { MetaDetailView(preview: $0) }
            .navigationDestination(for: StreamsRoute.self) { StreamsView(route: $0, play: play) }
    }
}

// CatalogRow and SearchResults are the iOS views minus the hidden scroll indicator (a mouse needs the scroller);
// PosterFlight stands in for the iOS-only poster zoom transition.

/// Titles in progress, most recent first. A poster opens its title's page, where Play has become Resume.
private struct ContinueRow: View {
    @Environment(WatchStore.self) private var watching

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Watching")
                .font(.title3.weight(.bold))
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(watching.items) { watched in
                        PosterLink(item: watched.route.item.meta)
                            .contextMenu {
                                Button("Remove from Continue Watching", systemImage: "xmark") { watching.remove(watched.id) }
                            }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }
}

private struct CatalogRow: View {
    let board: Board
    @Environment(AddonStore.self) private var store
    @State private var items: [MetaItem]?
    @State private var failed = false
    @State private var loadingMore = false
    @State private var ended = false   // the add-on has no further page

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(board.catalog.displayName) \(board.catalog.type.capitalized)")
                    .font(.title3.weight(.bold))
                Text(board.addon.manifest.name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if let items {
                        ForEach(items) { item in
                            PosterLink(item: item)
                                .onAppear {   // the last poster scrolling into view asks for the next page
                                    if item.id == items.last?.id { Task { await loadMore() } }
                                }
                        }
                        if loadingMore { PosterCard.placeholder }
                    } else if !failed {
                        ForEach(0..<6, id: \.self) { _ in PosterCard.placeholder }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
            .overlay {
                if failed {
                    Button("Couldn't load. Try Again", systemImage: "arrow.clockwise") {
                        Task { await load() }
                    }
                } else if items?.isEmpty == true {
                    Text("Nothing here yet").foregroundStyle(.secondary)
                }
            }
        }
        .task(id: board) { await load() }
    }

    private func load() async {
        failed = false
        ended = false
        do {
            items = try await store.client.catalog(board.addon, board.catalog)
        } catch {
            failed = !Task.isCancelled
        }
    }

    /// A page that fails or brings nothing new ends the row.
    private func loadMore() async {
        guard board.catalog.pageable, !ended, !loadingMore, let have = items else { return }
        loadingMore = true
        defer { loadingMore = false }
        let known = Set(have.map(\.id))
        let more = ((try? await store.client.catalog(board.addon, board.catalog, skip: have.count)) ?? [])
            .filter { !known.contains($0.id) }
        if more.isEmpty { ended = true } else if items == have { items = have + more }
    }
}

private struct SearchResults: View {
    let results: [MetaItem]?   // nil while searching
    let shown: [MetaItem]      // after the filters and the sort order
    let query: String          // the one `results` answers
    let stale: Bool            // a newer search is on its way
    let unanswered: [String]   // add-ons that failed this search
    let detailsProgress: Double?
    let retry: () -> Void
    let clearFilters: () -> Void

    var body: some View {
        found
            .opacity(stale && results != nil ? 0.4 : 1)
            .animation(.easeOut(duration: 0.15), value: stale)
    }

    @ViewBuilder private var found: some View {
        if let results {
            if results.isEmpty && !unanswered.isEmpty {
                // Not "no results": nobody can say what there is until the add-on answers.
                ContentUnavailableView {
                    Label("Search Didn't Finish", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("\(unanswered.formatted(.list(type: .and))) didn't answer. Check your connection, or the add-on.")
                } actions: {
                    Button("Try Again", action: retry)
                }
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if shown.isEmpty && detailsProgress == nil {
                ContentUnavailableView {
                    Label("No results match these filters", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text("\(results.count) results for “\(query)” are hidden.")
                } actions: {
                    Button("Clear Filters", action: clearFilters)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: PosterCard.defaultWidth), spacing: 12, alignment: .top)], spacing: 16) {
                        ForEach(shown) { item in
                            PosterLink(item: item)
                        }
                    }
                    .padding(16)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    // Ratings and countries arrive title by title; results join the grid as theirs comes in.
                    if let detailsProgress {
                        ProgressView(value: detailsProgress)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .accessibilityLabel("Loading ratings and countries")
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private extension Set {
    /// A toggle's view of one member: on while the set holds it.
    subscript(contains member: Element) -> Bool {
        get { contains(member) }
        set { if newValue { insert(member) } else { remove(member) } }
    }
}
