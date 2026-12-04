import Foundation
import Observation

/// One row of `search_index.json`: `{"i": id, "n": name, "u": number, "s": setId, "m": smallImageURL}`.
nonisolated struct SearchIndexEntry: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let number: String
    let setId: String
    let imageURL: String

    enum CodingKeys: String, CodingKey {
        case id = "i", name = "n", number = "u", setId = "s", imageURL = "m"
    }

    init(id: String, name: String, number: String, setId: String, imageURL: String) {
        self.id = id
        self.name = name
        self.number = number
        self.setId = setId
        self.imageURL = imageURL
    }

    init(card: PokemonCard, setId: String) {
        self.init(id: card.id, name: card.name, number: card.number, setId: setId, imageURL: card.images.small)
    }
}

extension CardVariant {
    /// Key used for this variant in `prices/{setId}_prices.json`.
    var priceKey: String {
        switch self {
        case .normal: return "normal"
        case .holo: return "holofoil"
        case .reverseHolo: return "reverseHolofoil"
        case .firstEdition: return "1stEditionHolofoil"
        }
    }
}

/// App-wide, in-memory catalog of every known card, built from the search index.
/// When the published index is unavailable, sets are added lazily via `ensureSetLoaded(_:)`.
@Observable @MainActor
final class CardCatalog {
    static let shared = CardCatalog()

    /// All sets, newest first by `releaseDate`.
    private(set) var sets: [SetManifestItem] = []
    private(set) var cardsById: [String: SearchIndexEntry] = [:]
    private(set) var isLoaded = false
    /// `false` when the index was built from only the newest sets (fallback mode).
    private(set) var isIndexComplete = false

    private var cardsBySet: [String: [SearchIndexEntry]] = [:]
    private var setsById: [String: SetManifestItem] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadingSets: Set<String> = []
    @ObservationIgnored private var fullCardsCache: [String: [PokemonCard]] = [:]
    @ObservationIgnored private var pricesCache: [String: [String: [String: Double]]] = [:]

    private init() {}

    // MARK: Loading

    func load() async {
        if isLoaded { return }
        if let loadTask { return await loadTask.value }
        let task = Task { @MainActor in
            if let manifest = try? await PokemonAPIService.shared.fetchSetsManifest() {
                self.sets = manifest.sorted { $0.releaseDate > $1.releaseDate }
                self.setsById = Dictionary(manifest.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            }
            if let result = try? await PokemonAPIService.shared.fetchSearchIndex() {
                self.isIndexComplete = result.isComplete
                self.merge(result.entries)
            }
            self.isLoaded = true
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    /// In fallback mode, fetches a set's card file and merges it into the index.
    func ensureSetLoaded(_ setId: String) async {
        guard !isIndexComplete, cardsBySet[setId] == nil, !loadingSets.contains(setId) else { return }
        loadingSets.insert(setId)
        defer { loadingSets.remove(setId) }
        if let cards = try? await fullCards(inSet: setId) {
            merge(cards.map { SearchIndexEntry(card: $0, setId: setId) })
        }
    }

    private func merge(_ entries: [SearchIndexEntry]) {
        var byId = cardsById
        var bySet = cardsBySet
        var touched = Set<String>()
        for entry in entries {
            byId[entry.id] = entry
            bySet[entry.setId, default: []].append(entry)
            touched.insert(entry.setId)
        }
        for setId in touched {
            var seen = Set<String>()
            bySet[setId] = bySet[setId]!
                .filter { seen.insert($0.id).inserted }
                .sorted { $0.number.localizedStandardCompare($1.number) == .orderedAscending }
        }
        cardsById = byId
        cardsBySet = bySet
    }

    // MARK: Lookup

    func set(_ setId: String) -> SetManifestItem? { setsById[setId] }

    func setName(_ setId: String) -> String {
        setsById[setId]?.name ?? PokemonAPIService.setLookup[setId] ?? setId.uppercased()
    }

    /// Sort rank of a set: 0 for the newest. Unknown sets sort last.
    func setRank(_ setId: String) -> Int {
        sets.firstIndex { $0.id == setId } ?? Int.max
    }

    /// Cards in a set, in collector-number order.
    func cards(inSet setId: String) -> [SearchIndexEntry] {
        cardsBySet[setId] ?? []
    }

    /// Matches every whitespace-separated token against name, number or set name.
    func search(_ query: String) -> [SearchIndexEntry] {
        let tokens = query.lowercased().split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        var setNameCache: [String: String] = [:]
        return cardsById.values.filter { entry in
            let setLabel = setNameCache[entry.setId] ?? {
                let n = self.setName(entry.setId).lowercased()
                setNameCache[entry.setId] = n
                return n
            }()
            return tokens.allSatisfy { token in
                entry.name.lowercased().contains(token)
                    || entry.number.lowercased() == token
                    || entry.number.lowercased().trimmingLeadingZeros == token.trimmingLeadingZeros
                    || setLabel.contains(token)
                    || entry.setId.lowercased() == token
            }
        }
        .sorted {
            let r0 = setRank($0.setId), r1 = setRank($1.setId)
            if r0 != r1 { return r0 < r1 }
            return $0.number.localizedStandardCompare($1.number) == .orderedAscending
        }
    }

    // MARK: Full data (cached per session)

    func fullCards(inSet setId: String) async throws -> [PokemonCard] {
        if let cached = fullCardsCache[setId] { return cached }
        let cards = try await PokemonAPIService.shared.fetchCards(for: setId)
        fullCardsCache[setId] = cards
        return cards
    }

    func prices(forSet setId: String) async -> [String: [String: Double]] {
        if let cached = pricesCache[setId] { return cached }
        let prices = (try? await PokemonAPIService.shared.fetchPrices(for: setId)) ?? [:]
        pricesCache[setId] = prices
        return prices
    }

    /// Market price for one variant of a card, if known.
    static func price(number: String, variant: CardVariant, in prices: [String: [String: Double]]) -> Double? {
        prices[number]?[variant.priceKey]
    }

    /// Cheapest listed price for any variant of a card.
    static func lowestPrice(number: String, in prices: [String: [String: Double]]) -> Double? {
        prices[number]?.values.min()
    }
}

extension String {
    var trimmingLeadingZeros: String {
        let trimmed = drop { $0 == "0" }
        return trimmed.isEmpty ? self : String(trimmed)
    }
}
