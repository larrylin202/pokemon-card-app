import SwiftUI
import SwiftData

/// Fetches a card's set data and prices by id, then shows `CardDetailView`.
struct CardDetailLoader: View {
    let cardId: String
    let setCode: String

    @Query private var ownedCards: [OwnedCard]
    @State private var card: PokemonCard?
    @State private var prices: [String: [String: Double]] = [:]
    @State private var errorMessage: String?

    init(cardId: String, setCode: String) {
        self.cardId = cardId
        self.setCode = setCode
        let target = setCode
        _ownedCards = Query(filter: #Predicate<OwnedCard> { $0.setCode == target })
    }

    var body: some View {
        Group {
            if let card {
                CardDetailView(card: card, setCode: setCode, ownedCardsForSet: ownedCards, prices: prices)
            } else if let errorMessage {
                ContentUnavailableView("Couldn't Load Card", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView("Loading card...")
            }
        }
        .task(id: cardId) {
            do {
                async let cards = CardCatalog.shared.fullCards(inSet: setCode)
                async let priceMap = CardCatalog.shared.prices(forSet: setCode)
                let (allCards, fetchedPrices) = try await (cards, priceMap)
                prices = fetchedPrices
                if let match = allCards.first(where: { $0.id == cardId }) {
                    card = match
                } else {
                    errorMessage = "Card \(cardId) was not found in set \(setCode)."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Card image in the same style as `SetDetailView`'s grid.
struct CardThumbnail: View {
    let imageURL: String?
    var isOwned: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RemoteCardImage(url: imageURL.flatMap(URL.init(string:))) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.2))
                .aspectRatio(0.714, contentMode: .fit)
        }
        .grayscale(isOwned ? 0.0 : 0.9)
        // A wash instead of transparency, so a card you don't own looks the same on any
        // background. Dark mode uses a lighter wash, so the card stays easy to see.
        .overlay {
            if !isOwned {
                colorScheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Small capsule badge drawn over a card's corner.
struct CardBadge: View {
    let text: String
    var color: Color = .blue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.caption2.weight(.heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            // In dark mode a plain gray capsule blends into dimmed cards, so it gets darker
            // with a light outline.
            .background(colorScheme == .dark && color == .gray ? Color(white: 0.12) : color, in: Capsule())
            .overlay {
                if colorScheme == .dark { Capsule().stroke(.white.opacity(0.35), lineWidth: 1) }
            }
            .padding(4)
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}
