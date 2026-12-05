import SwiftUI
import SwiftData

struct CardVariantTrackerView: View {
    let cardId: String
    let setCode: String
    let cardNumber: String
    let printings: [CardPrinting]
    let variantPrices: [String: Double]? // [variantKey: price]
    let ownedVariants: [OwnedCard]

    @Environment(\.modelContext) private var modelContext

    /// Owned copies keyed like `CardPrinting.id`.
    private var quantityByPrinting: [String: Int] {
        Dictionary(
            ownedVariants.map { ("\($0.variant.rawValue)|\($0.variantDetail ?? "")", $0.quantity) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    var body: some View {
        let regular = printings.filter(\.isMaster)
        let special = printings.filter { !$0.isMaster }
        VStack(spacing: 10) {
            ForEach(regular) { row($0) }
            if !special.isEmpty {
                Text("Special Printings")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                ForEach(special) { row($0) }
            }
        }
    }

    private func row(_ printing: CardPrinting) -> some View {
                let variant = printing.variant
                let currentCount = quantityByPrinting[printing.id] ?? 0
                let price = printing.detail == nil ? getPrice(for: variant) : nil

                return HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(printing.label)
                            .font(.subheadline.bold())
                            .foregroundStyle(currentCount > 0 ? .primary : .secondary)

                        if let price {
                            Text(price, format: .currency(code: "USD"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No price")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 12) {
                        Button {
                            OwnedCard.removeCard(
                                cardId: cardId,
                                variant: variant,
                                detail: printing.detail,
                                in: modelContext
                            )
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(currentCount > 0 ? .red : .gray.opacity(0.3))
                        }
                        .disabled(currentCount == 0)

                        Text("\(currentCount)")
                            .font(.subheadline.monospacedDigit().bold())
                            .frame(minWidth: 20)

                        Button {
                            OwnedCard.addCard(
                                cardId: cardId,
                                setCode: setCode,
                                cardNumber: cardNumber,
                                variant: variant,
                                detail: printing.detail,
                                in: modelContext
                            )
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.green)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func getPrice(for variant: CardVariant) -> Double? {
        variantPrices?[variant.priceKey]
    }
}
