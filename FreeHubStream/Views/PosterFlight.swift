import SwiftUI

/// Carries a poster between its card and the details page. The zoom navigation transition is iOS-only, so the
/// NavigationStack pushes and pops as usual while one image, drawn above the stack, moves from the card's frame to
/// the page's poster and back. The card and the page's poster hide for the length of the move, so there is only
/// ever one poster on screen.
@Observable
final class PosterFlight {
    struct Card {
        var id: String            // the title's id
        var frame = CGRect.zero   // the poster, in global coordinates
        var image: Image?         // nil until it has loaded
    }

    struct Flying {
        var card: UUID
        var id: String
        var image: Image
        var cardFrame: CGRect
        var detailFrame: CGRect
        var toDetail: Bool
    }

    private(set) var flying: Flying?
    // Bookkeeping the views write while scrolling and loading; nothing redraws for it.
    @ObservationIgnored var cards: [UUID: Card] = [:]   // the poster cards on screen
    @ObservationIgnored var origin: UUID?               // the card last clicked: a title can sit in several rows
    @ObservationIgnored var bounds = CGRect.zero        // the stack's own frame
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored private var detail: (id: String, frame: CGRect, image: Image?)?

    /// The card a title's poster flies from and to, if it is on screen with its image loaded.
    private func card(for id: String) -> (key: UUID, frame: CGRect, image: Image)? {
        let key = origin.flatMap { cards[$0]?.id == id ? $0 : nil } ?? cards.first { $0.value.id == id }?.key
        guard !reduceMotion, let key, let card = cards[key], let image = card.image, card.frame.intersects(bounds) else { return nil }
        return (key, card.frame, image)
    }

    /// What the details page draws until its own, larger poster has loaded: the image that just landed there.
    func cardImage(for id: String) -> Image? { card(for: id)?.image }

    /// The details page reports its poster's frame; the first report after the page opens starts the flight to it.
    func opened(_ id: String, at frame: CGRect) {
        let opening = detail?.id != id
        detail = (id, frame, opening ? nil : detail?.image)
        if opening, let card = card(for: id) {
            flying = Flying(card: card.key, id: id, image: card.image, cardFrame: card.frame, detailFrame: frame, toDetail: true)
        }
    }

    func detailLoaded(_ image: Image) { detail?.image = image }

    /// The stack is back at its root: fly the poster home. A flight still on its way there turns around.
    func closed() {
        defer { detail = nil }
        guard let detail else { return }
        if flying?.id == detail.id {
            flying?.toDetail = false
        } else if let card = card(for: detail.id) {
            flying = Flying(card: card.key, id: detail.id, image: detail.image ?? card.image, cardFrame: card.frame,
                            detailFrame: detail.frame, toDetail: false)
        }
    }

    func landed(atDetail: Bool) {
        if flying?.toDetail == atDetail { flying = nil }
    }
}

/// A poster card that opens its title's page, and where the poster flies from and back to.
struct PosterLink: View {
    let item: MetaItem
    var width = PosterCard.defaultWidth
    @Environment(PosterFlight.self) private var flight
    @State private var key = UUID()

    var body: some View {
        NavigationLink(value: item) {
            PosterCard(item: item, width: width, posterHidden: flight.flying?.card == key) {
                flight.cards[key, default: .init(id: item.id)].image = $0
            }
        }
        .buttonStyle(PressableStyle())
        .simultaneousGesture(TapGesture().onEnded { flight.origin = key })
        // The poster is the top of the card: `width` wide and half as tall again.
        .onGeometryChange(for: CGRect.self) { [width] in
            CGRect(origin: $0.frame(in: .global).origin, size: CGSize(width: width, height: width * 1.5))
        } action: {
            flight.cards[key, default: .init(id: item.id)].frame = $0
        }
        .onDisappear { flight.cards[key] = nil }
    }
}

extension View {
    /// For a NavigationStack whose root shows PosterLinks; `depth` is the count of its path.
    func posterFlight(depth: Int) -> some View { modifier(PosterFlightStack(depth: depth)) }
}

private struct PosterFlightStack: ViewModifier {
    let depth: Int
    @Environment(PosterFlight.self) private var flight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { flight.bounds = $0 }
            .onChange(of: reduceMotion, initial: true) { flight.reduceMotion = reduceMotion }
            .onChange(of: depth) { if depth == 0 { flight.closed() } }
    }
}

/// Where the moving poster is drawn: above the whole split view, because a stack's own overlay sits below its
/// pushed pages.
struct PosterFlightOverlay: View {
    @Environment(PosterFlight.self) private var flight

    var body: some View {
        GeometryReader { proxy in
            if let flying = flight.flying {
                FlyingPoster(flying: flying, origin: proxy.frame(in: .global).origin, landed: flight.landed)
                    .id(flying.card)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// The one moving element. Only its frame animates (and the page poster's shadow with it), so the corner radius
/// is the cards' own from start to finish.
private struct FlyingPoster: View {
    let flying: PosterFlight.Flying
    let origin: CGPoint
    let landed: (Bool) -> Void
    @State private var atDetail: Bool

    init(flying: PosterFlight.Flying, origin: CGPoint, landed: @escaping (Bool) -> Void) {
        self.flying = flying
        self.origin = origin
        self.landed = landed
        _atDetail = State(initialValue: !flying.toDetail)
    }

    var body: some View {
        let frame = atDetail ? flying.detailFrame : flying.cardFrame
        Color.clear
            .overlay { flying.image.resizable().scaledToFill() }
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(atDetail ? 0.25 : 0), radius: 12, y: 6)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
            .onChange(of: flying.toDetail, initial: true) { _, target in
                // Critically damped, so it lands without overshoot; it is taken away once it has fully settled.
                withAnimation(.spring(duration: 0.35, bounce: 0), completionCriteria: .removed) {
                    atDetail = target
                } completion: {
                    landed(target)
                }
            }
    }
}
