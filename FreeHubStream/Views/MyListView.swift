import SwiftUI

/// Saved titles as a poster grid, opening the same pages as Browse.
struct MyListView: View {
    @Environment(MyListStore.self) private var myList
    @Environment(SwipeRoutes.self) private var swipes
    @Binding var path: NavigationPath
    let play: (Playing) -> Void
    @State private var left: [NavigationPath] = []   // the pages Back has left, most recent last, for Forward

    var body: some View {
        let _ = swipes.route(back: path.isEmpty ? nil : { path.removeLast() }, forward: left.last.map { page in { path = page } })
        NavigationStack(path: $path) {
            Group {
                if myList.items.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Saved Yet", systemImage: "list.and.film")
                    } description: {
                        Text("Open a movie or series and click + next to Play to keep it here.")
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12, alignment: .top)], spacing: 16) {
                            ForEach(myList.items) { saved in
                                PosterLink(item: saved.meta)
                            }
                        }
                        .padding(20)
                    }
                }
            }
            .navigationTitle("My List")
            .watchDestinations(play: play)
        }
        .posterFlight(depth: path.count)
        .onChange(of: path) { old, new in
            if left.last == new {
                left.removeLast()         // Forward put this page back
            } else if new.count < old.count {
                left.append(old)          // Back, by swipe or by the toolbar button
            } else {
                left.removeAll()          // somewhere new: nothing to go forward to
            }
        }
    }
}
