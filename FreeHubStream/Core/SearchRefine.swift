import Foundation

// Filtering and sorting of search results. Pure, so LogicTests covers it without the UI.

nonisolated extension MetaItem {
    /// First 4-digit year in `releaseInfo`: "2019–2022" and "2019-" are both 2019.
    var year: Int? {
        releaseInfo?.firstMatch(of: /\b\d{4}\b/).flatMap { Int($0.output) }
    }

    /// IMDb rating on its 0 to 10 scale; nil when it is missing or not a number.
    var rating: Double? {
        guard let rating = imdbRating.flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }),
              (0...10).contains(rating) else { return nil }
        return rating
    }

    /// Add-ons list co-productions in one string: "United Kingdom, United States".
    var countries: [String] {
        (country ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

nonisolated enum RatingBucket: String, CaseIterable, Sendable {
    case below2 = "Below 2", from2to4 = "2 to 4", from4to8 = "4 to 8", from8to10 = "8 to 10"

    func contains(_ rating: Double) -> Bool {
        switch self {
        case .below2: rating < 2
        case .from2to4: rating >= 2 && rating < 4
        case .from4to8: rating >= 4 && rating < 8
        case .from8to10: rating >= 8 && rating <= 10
        }
    }
}

/// An empty group lets everything through; groups combine with AND, the choices inside a group with OR.
nonisolated struct SearchFilter: Equatable, Sendable {
    var types: Set<String> = []
    var ratings: Set<RatingBucket> = []
    var year: Int?
    var country: String?

    var isActive: Bool { self != SearchFilter() }

    /// A title with no rating (or no known country) fails only while that group has a selection.
    func matches(_ item: MetaItem) -> Bool {
        (types.isEmpty || types.contains(item.type))
            && (ratings.isEmpty || item.rating.map { rating in ratings.contains { $0.contains(rating) } } == true)
            && (year == nil || item.year == year)
            && (country.map(item.countries.contains) ?? true)
    }
}

nonisolated enum SearchSort: String, CaseIterable, Sendable {
    case relevance = "Relevance"   // the add-on order
    case nameAscending = "A to Z", nameDescending = "Z to A"
    case ratingDescending = "Rating: High to Low", ratingAscending = "Rating: Low to High"

    var needsRating: Bool { self == .ratingDescending || self == .ratingAscending }

    /// Stable: ties keep the add-on order. Unrated titles go last in both rating orders.
    func apply(_ items: [MetaItem]) -> [MetaItem] {
        let order: (MetaItem, MetaItem) -> ComparisonResult
        switch self {
        case .relevance: return items
        case .nameAscending: order = { Self.byName($0, $1) }
        case .nameDescending: order = { Self.byName($1, $0) }
        case .ratingDescending: order = { Self.byRating($0, $1, ascending: false) }
        case .ratingAscending: order = { Self.byRating($0, $1, ascending: true) }
        }
        return items.enumerated().sorted {
            let result = order($0.element, $1.element)
            return result == .orderedSame ? $0.offset < $1.offset : result == .orderedAscending
        }.map(\.element)
    }

    private static func byName(_ a: MetaItem, _ b: MetaItem) -> ComparisonResult {
        a.name.compare(b.name, options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func byRating(_ a: MetaItem, _ b: MetaItem, ascending: Bool) -> ComparisonResult {
        switch (a.rating, b.rating) {
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        case let (x?, y?): x == y ? .orderedSame : (x < y) == ascending ? .orderedAscending : .orderedDescending
        }
    }
}
