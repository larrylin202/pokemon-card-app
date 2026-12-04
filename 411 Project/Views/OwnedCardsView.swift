import SwiftUI
import SwiftData

enum OwnedSort: String, CaseIterable, Identifiable {
    case set = "Set"
    case name = "Name"
    case value = "Value"
    var id: String { rawValue }
}

/// One card (all variants combined) in the user's collection.
struct OwnedCardSummary: Identifiable {
    let cardId: String
    let setCode: String
    let cardNumber: String
    let quantity: Int
    let value: Double
    let entry: SearchIndexEntry?
    var id: String { cardId }
    var name: String { entry?.name ?? cardId }
}

struct OwnedCardsView: View {
    @Query private var ownedCards: [OwnedCard]
    @State private var catalog = CardCatalog.shared
    @State private var pricesBySet: [String: [String: [String: Double]]] = [:]
    @State private var searchText = ""
    @State private var sort: OwnedSort = .set

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private var summaries: [OwnedCardSummary] {
        Dictionary(grouping: ownedCards, by: \.cardId).map { cardId, records in
            let first = records[0]
            let prices = pricesBySet[first.setCode] ?? [:]
            let value = records.reduce(0.0) { total, record in
                total + Double(record.quantity) * (CardCatalog.price(number: record.cardNumber, variant: record.variant, in: prices) ?? 0)
            }
            return OwnedCardSummary(
                cardId: cardId,
                setCode: first.setCode,
                cardNumber: first.cardNumber,
                quantity: records.reduce(0) { $0 + $1.quantity },
                value: value,
                entry: catalog.cardsById[cardId]
            )
        }
    }

    private var filtered: [OwnedCardSummary] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return summaries }
        return summaries.filter {
            $0.name.lowercased().contains(query)
                || $0.cardNumber.lowercased() == query
                || catalog.setName($0.setCode).lowercased().contains(query)
        }
    }

    private func byNumber(_ a: OwnedCardSummary, _ b: OwnedCardSummary) -> Bool {
        a.cardNumber.localizedStandardCompare(b.cardNumber) == .orderedAscending
    }

    private var groups: [(title: String, cards: [OwnedCardSummary])] {
        let cards = filtered
        switch sort {
        case .set:
            return Dictionary(grouping: cards, by: \.setCode)
                .sorted { catalog.setRank($0.key) < catalog.setRank($1.key) }
                .map { (catalog.setName($0.key), $0.value.sorted(by: byNumber)) }
        case .name:
            return [("", cards.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })]
        case .value:
            return [("", cards.sorted { $0.value > $1.value })]
        }
    }

    var body: some View {
        ScrollView {
            header
                .padding(.horizontal)

            Picker("Sort", selection: $sort) {
                ForEach(OwnedSort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            if ownedCards.isEmpty {
                ContentUnavailableView("No Cards Yet", systemImage: "rectangle.stack", description: Text("Scan or add cards to see them here."))
                    .padding(.top, 40)
            }

            LazyVGrid(columns: columns, spacing: 12, pinnedViews: [.sectionHeaders]) {
                ForEach(groups, id: \.title) { group in
                    Section {
                        ForEach(group.cards) { card in
                            NavigationLink {
                                CardDetailLoader(cardId: card.cardId, setCode: card.setCode)
                            } label: {
                                cell(card)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        if !group.title.isEmpty {
                            Text(group.title)
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                                .background(.bar)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Owned Cards")
        .searchable(text: $searchText, prompt: "Search owned cards")
        .task(id: Set(ownedCards.map(\.setCode))) {
            await catalog.load()
            for setCode in Set(ownedCards.map(\.setCode)) where pricesBySet[setCode] == nil {
                await catalog.ensureSetLoaded(setCode)
                pricesBySet[setCode] = await catalog.prices(forSet: setCode)
            }
        }
    }

    private var header: some View {
        let all = summaries
        return HStack(spacing: 0) {
            stat("\(all.count)", "Unique")
            Divider().frame(height: 32)
            stat("\(all.reduce(0) { $0 + $1.quantity })", "Copies")
            Divider().frame(height: 32)
            stat(all.reduce(0) { $0 + $1.value }.formatted(.currency(code: "USD")), "Market Value")
        }
        .padding(.vertical, 12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func cell(_ card: OwnedCardSummary) -> some View {
        VStack(spacing: 4) {
            CardThumbnail(imageURL: card.entry?.imageURL)
                .overlay(alignment: .topTrailing) {
                    CardBadge(text: "×\(card.quantity)")
                }
            Text(sort == .set ? "#\(card.cardNumber)" : card.name)
                .font(.caption2.bold())
                .lineLimit(1)
            if card.value > 0 {
                Text(card.value, format: .currency(code: "USD"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct WishlistView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \WishlistItem.dateAdded, order: .reverse) private var items: [WishlistItem]
    @State private var catalog = CardCatalog.shared
    @State private var pricesBySet: [String: [String: [String: Double]]] = [:]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private func price(for item: WishlistItem) -> Double? {
        guard let number = catalog.cardsById[item.cardId]?.number else { return nil }
        return CardCatalog.lowestPrice(number: number, in: pricesBySet[item.setCode] ?? [:])
    }

    var body: some View {
        ScrollView {
            let total = items.compactMap(price(for:)).reduce(0, +)
            VStack(spacing: 2) {
                Text(total, format: .currency(code: "USD"))
                    .font(.title2.bold().monospacedDigit())
                Text("Cost to complete · \(items.count) card\(items.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)

            if items.isEmpty {
                ContentUnavailableView("Wishlist Empty", systemImage: "heart", description: Text("Tap the heart on any card to add it here."))
                    .padding(.top, 40)
            }

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(items) { item in
                    let entry = catalog.cardsById[item.cardId]
                    NavigationLink {
                        CardDetailLoader(cardId: item.cardId, setCode: item.setCode)
                    } label: {
                        VStack(spacing: 4) {
                            CardThumbnail(imageURL: entry?.imageURL)
                            Text(entry?.name ?? item.cardId)
                                .font(.caption2.bold())
                                .lineLimit(1)
                            Text(price(for: item).map { $0.formatted(.currency(code: "USD")) } ?? "No price")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Remove from Wishlist", systemImage: "heart.slash", role: .destructive) {
                            modelContext.delete(item)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Wishlist")
        .task(id: Set(items.map(\.setCode))) {
            await catalog.load()
            for setCode in Set(items.map(\.setCode)) where pricesBySet[setCode] == nil {
                await catalog.ensureSetLoaded(setCode)
                pricesBySet[setCode] = await catalog.prices(forSet: setCode)
            }
        }
    }
}
