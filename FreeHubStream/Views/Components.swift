import SwiftUI

// Shared pieces, copied unchanged from the iOS app (Views/Watch/WatchView.swift, Views/Components.swift,
// Views/Sites/SiteDetailView.swift).

struct PosterCard: View {
    static let defaultWidth: CGFloat = 180

    let item: MetaItem
    var width = defaultWidth
    var posterHidden = false   // while the poster transition draws it instead
    var loaded: ((Image) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: item.poster, loaded: loaded)
                .frame(width: width, height: width * 1.5)
                .opacity(posterHidden ? 0 : 1)
            Text(item.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    static var placeholder: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.fill.tertiary)
                .frame(width: 180, height: 270)
            Text("Loading title").font(.caption).lineLimit(2, reservesSpace: true)
        }
        .redacted(reason: .placeholder)
    }
}

struct PosterImage: View {
    let url: String?
    var cornerRadius: CGFloat = 12
    var placeholder: Image?   // drawn until the image loads, instead of the film icon
    var loaded: ((Image) -> Void)?

    /// Takes exactly the size it's offered and fills it. The image sits in an overlay so its aspect-fill size
    /// never reaches layout: a backdrop much wider than tall used to widen the whole detail page off-screen.
    var body: some View {
        Color.clear
            .overlay {
                AsyncImage(url: url.flatMap(URL.init(string:)), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                            .onAppear { loaded?(image) }
                    default:
                        if let placeholder {
                            placeholder.resizable().scaledToFill()
                        } else {
                            ZStack {
                                Rectangle().fill(.fill.tertiary)
                                Image(systemName: "film").font(.title2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Scales down on touch-down with a critically damped spring, so taps feel immediate.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.3, bounce: 0), value: configuration.isPressed)
    }
}

struct Badge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.15), in: .capsule)
    }
}
