import SwiftUI
import SwiftData

/// How a set's cards are laid out. The choice is remembered for every set.
enum SetViewStyle: String, CaseIterable, Identifiable {
    case grid, list, binder
    var id: String { rawValue }

    var title: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
        case .binder: "Binder"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: "square.grid.3x3"
        case .list: "list.bullet"
        case .binder: "book.closed"
        }
    }
}

/// Whether a set view gives each variant of a card its own slot.
enum SetVariantSplit: String, CaseIterable, Identifiable {
    /// One slot per card.
    case off
    /// A slot per regular variant: normal, holo, reverse holo, 1st edition, shadowless...
    case master
    /// Also stamped, cosmos holo, jumbo, staff and other special printings.
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .master: "Master Set"
        case .all: "All Variants"
        }
    }
}

/// Pockets per page in a set's binder view.
enum SetBinderSize: Int, CaseIterable, Identifiable {
    case nine = 9, twelve = 12, sixteen = 16
    var id: Int { rawValue }

    var rows: Int { self == .nine ? 3 : 4 }
    var columns: Int { self == .sixteen ? 4 : 3 }
    var title: String { "\(rawValue)-Pocket (\(columns)×\(rows))" }
}

/// A set's cards as a grid, list or binder.
///
/// Holds only the set's id and name, so SwiftUI sees it as unchanged when navigation
/// rebuilds it. The content view creates an `@Query` in its init, which never compares
/// equal; pushed directly, every rebuild re-pushed the opened card and looped forever.
struct SetDetailView: View {
    let setId: String
    let setName: String

    var body: some View {
        SetDetailContent(setId: setId, setName: setName)
    }
}

private struct SetDetailContent: View {
    let setId: String
    let setName: String

    @Environment(\.modelContext) private var modelContext

    // Query owned cards for this specific set
    @Query private var ownedCards: [OwnedCard]

    @State private var setCards: [PokemonCard] = []
    @State private var isLoading = true
    @State private var prices: [String: [String: Double]] = [:]
    @State private var errorMessage: String?

    @AppStorage("setViewStyle") private var style: SetViewStyle = .grid
    @AppStorage("setBinderSize") private var binderSize: SetBinderSize = .nine
    /// Separate slots for a card's variants: none, master set variants, or every printing.
    @AppStorage("setVariantSplit") private var variantSplit: SetVariantSplit = .off
    /// The older on/off setting, moved to `variantSplit` on first appearance.
    @AppStorage("setSplitVariants") private var legacySplitVariants = false
    /// Page color in the binder view, as a hex string. Empty means the app's accent color.
    @AppStorage("setBinderColor") private var binderColorHex = ""
    @State private var showBinderSettings = false
    @State private var binderPage = 0
    /// A card opened from the binder view (its pages live outside SwiftUI navigation).
    @State private var openCardId: String?
    /// A card opened from the grid or list. Pushed by id: inline NavigationLink destinations
    /// in a list of hundreds of rows made SwiftUI spin when one was tapped.
    @State private var pushedCardId: String?

    // 3-column grid layout
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    // Initialize @Query with a dynamic predicate matching setId
    init(setId: String, setName: String) {
        self.setId = setId
        self.setName = setName

        let targetSet = setId
        _ownedCards = Query(
            filter: #Predicate<OwnedCard> { card in
                card.setCode == targetSet
            },
            sort: \.cardNumber
        )
    }

    /// One slot of the set: a card, or with variants split, one printing of a card.
    private var entries: [SetEntry] {
        setCards.flatMap { card -> [SetEntry] in
            switch variantSplit {
            case .off: [SetEntry(card: card, printing: nil)]
            case .master: card.masterPrintings.map { SetEntry(card: card, printing: $0) }
            case .all: card.printings.map { SetEntry(card: card, printing: $0) }
            }
        }
    }

    /// Owned copies of an entry: of that printing, or of any printing when variants aren't split.
    private func quantity(of entry: SetEntry) -> Int {
        ownedCards
            .filter { owned in
                guard owned.cardId == entry.card.id else { return false }
                guard let printing = entry.printing else { return true }
                return owned.variant == printing.variant && owned.variantDetail == printing.detail
            }
            .reduce(0) { $0 + $1.quantity }
    }

    /// Keys of owned entries, for quick lookups in the grid and binder.
    private var ownedKeys: Set<String> {
        var keys = Set<String>()
        for owned in ownedCards where owned.quantity > 0 {
            keys.insert(SetEntry.key(cardId: owned.cardId, printing: nil))
            keys.insert(SetEntry.key(cardId: owned.cardId, printing: CardPrinting(variant: owned.variant, detail: owned.variantDetail, isMaster: true)))
        }
        return keys
    }

    var body: some View {
        content
            .navigationTitle(setName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("View", selection: $style) {
                            ForEach(SetViewStyle.allCases) { style in
                                Label(style.title, systemImage: style.systemImage).tag(style)
                            }
                        }
                        .pickerStyle(.inline)

                        Section {
                            Picker(selection: $variantSplit) {
                                ForEach(SetVariantSplit.allCases) { Text($0.title).tag($0) }
                            } label: {
                                Label("Split Variants", systemImage: "square.stack.3d.up")
                                Text(variantSplit.title)
                            }
                            .pickerStyle(.menu)
                        }

                        if style == .binder {
                            Button("Binder Settings", systemImage: "gearshape") {
                                showBinderSettings = true
                            }
                        }
                    } label: {
                        Label("View Options", systemImage: style.systemImage)
                    }
                }
            }
            // Binder pages live in UIKit, outside SwiftUI navigation, so their cards open in a sheet.
            .sheet(item: Binding(
                get: { openCardId.flatMap { id in setCards.first { $0.id == id } } },
                set: { openCardId = $0?.id }
            )) { card in
                NavigationStack {
                    detail(for: card)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { openCardId = nil }
                            }
                        }
                }
            }
            .navigationDestination(item: $pushedCardId) { id in
                if let card = setCards.first(where: { $0.id == id }) {
                    detail(for: card)
                }
            }
            .sheet(isPresented: $showBinderSettings) {
                SetBinderSettingsSheet(binderSize: $binderSize, colorHex: $binderColorHex)
            }
            .onAppear {
                if legacySplitVariants {
                    variantSplit = .master
                    legacySplitVariants = false
                }
            }
            .onChange(of: variantSplit) {
                // Slots move between pages when variants are split or joined.
                binderPage = 0
            }
            .task {
                do {
                    setCards = try await PokemonAPIService.shared.fetchCards(for: setId)
                } catch {
                    errorMessage = error.localizedDescription
                }
                isLoading = false

                // Prices are optional: if they fail, the cards still show, just without prices.
                prices = (try? await PokemonAPIService.shared.fetchPrices(for: setId)) ?? [:]
            }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView("Loading set...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView(
                "Failed to Load Cards",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
        } else {
            let entries = entries
            let owned = ownedKeys
            Group {
                switch style {
                case .grid: gridView(entries, owned: owned)
                case .list: listView(entries)
                case .binder: binderView(entries, owned: owned)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                SetProgressHeader(
                    owned: entries.filter { owned.contains($0.key) }.count,
                    total: entries.count,
                    split: variantSplit
                )
            }
        }
    }

    // MARK: - Grid

    private func gridView(_ entries: [SetEntry], owned: Set<String>) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(entries) { entry in
                    let isOwned = owned.contains(entry.key)

                    Button {
                        pushedCardId = entry.card.id
                    } label: {
                        VStack(spacing: 4) {
                            CardThumbnail(imageURL: entry.card.images.small, isOwned: isOwned)
                                .overlay(alignment: .bottom) {
                                    if let badge = entry.badge { CardBadge(text: badge, color: .gray) }
                                }

                            Text("#\(entry.card.number)")
                                .font(.caption2.bold())
                                .foregroundStyle(isOwned ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
    }

    // MARK: - List

    // A lazy stack, not a List: a List here sent SwiftUI into an endless update loop
    // whenever a card was opened from it.
    private func listView(_ entries: [SetEntry]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    listRow(entry)
                    Divider().padding(.leading, 72)
                }
            }
        }
    }

    @ViewBuilder
    private func listRow(_ entry: SetEntry) -> some View {
            let quantity = quantity(of: entry)

            Button {
                pushedCardId = entry.card.id
            } label: {
                HStack(spacing: 12) {
                    CardThumbnail(imageURL: entry.card.images.small, isOwned: quantity > 0)
                        .frame(width: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.card.name)
                            .font(.body)
                            .foregroundStyle(quantity > 0 ? .primary : .secondary)
                        Text(entry.printing.map { "#\(entry.card.number) · \($0.label)" } ?? "#\(entry.card.number)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        if let price = price(of: entry) {
                            Text(price, format: .currency(code: "USD"))
                                .font(.subheadline.monospacedDigit())
                        }
                        if quantity > 0 {
                            Label("\(quantity)", systemImage: "checkmark.circle.fill")
                                .font(.caption.bold())
                                .foregroundStyle(.green)
                        }
                    }

                    Image(systemName: "chevron.right")
                        .font(.footnote.bold())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
    }

    /// Market price of the entry's variant, or of the card's first variant that has one.
    /// Special printings (stamps, cosmos...) have no price of their own in the data.
    private func price(of entry: SetEntry) -> Double? {
        let card = entry.card
        if let printing = entry.printing {
            guard printing.detail == nil else { return nil }
            return prices[card.number]?[printing.variant.priceKey]
        }
        return card.mappedVariants.lazy.compactMap { prices[card.number]?[$0.priceKey] }.first
    }

    // MARK: - Binder

    private func binderView(_ entries: [SetEntry], owned: Set<String>) -> some View {
        let size = binderSize
        let perPage = size.rawValue
        let pageCount = max(1, (entries.count + perPage - 1) / perPage)

        return VStack(spacing: 8) {
            BinderPager(
                pageCount: pageCount,
                currentPage: $binderPage,
                container: modelContext.container
            ) { page in
                SetBinderPageView(
                    entries: Array(entries.dropFirst(page * perPage).prefix(perPage)),
                    rows: size.rows,
                    columns: size.columns,
                    page: page,
                    ownedKeys: owned,
                    color: binderColorHex.isEmpty ? .accentColor : Color(hex: binderColorHex)
                ) { card in
                    openCardId = card.id
                }
            }
            // A new pocket size or slot list rebuilds the pages.
            .id("\(size.rawValue)-\(variantSplit.rawValue)-\(binderColorHex)")

            Text("Page \(min(binderPage, pageCount - 1) + 1) of \(pageCount)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
        }
        .background(Color(.systemGroupedBackground))
        .onChange(of: binderSize) {
            // Pages are cut differently now; start again from page 1.
            binderPage = 0
        }
    }

    private func detail(for card: PokemonCard) -> some View {
        CardDetailView(
            card: card,
            setCode: setId,
            ownedCardsForSet: ownedCards,
            prices: prices
        )
    }
}

/// A slot in a set view: a card, or one printing of a card when variants are split.
struct SetEntry: Identifiable {
    let card: PokemonCard
    let printing: CardPrinting?

    var id: String { key }
    var key: String { Self.key(cardId: card.id, printing: printing) }
    var variant: CardVariant? { printing?.variant }

    static func key(cardId: String, printing: CardPrinting?) -> String {
        guard let printing else { return "\(cardId)|any" }
        return "\(cardId)|\(printing.id)"
    }

    /// Label on the card for variants other than the regular print.
    var badge: String? {
        if let detail = printing?.detailLabel { return detail }
        return switch variant {
        case .holo: "Holo"
        case .reverseHolo: "Reverse"
        case .firstEdition: "1st Ed."
        case .normal, nil: nil
        }
    }
}

/// "123 / 226 collected" with a bar, pinned to the top of a set.
private struct SetProgressHeader: View {
    let owned: Int
    let total: Int
    let split: SetVariantSplit

    private var fraction: Double { total == 0 ? 0 : Double(owned) / Double(total) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(split == .off ? "Collected" : split.title)
                    .font(.subheadline.bold())
                Spacer()
                Text("\(owned) / \(total)")
                    .font(.subheadline.monospacedDigit())
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
                .tint(fraction >= 1 ? .green : .accentColor)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

/// One page of a set shown as a binder: the set's slots in order, dimmed when not owned.
private struct SetBinderPageView: View {
    let entries: [SetEntry]
    let rows: Int
    let columns: Int
    let page: Int
    let ownedKeys: Set<String>
    let color: Color
    let onOpen: (PokemonCard) -> Void

    var body: some View {
        GeometryReader { geo in
            // Fit the whole grid on screen, keeping the card aspect ratio.
            let spacing: CGFloat = 6
            let maxW = (geo.size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let maxH = (geo.size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
            let cellW = min(maxW, maxH * 0.714)

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cellW), spacing: spacing), count: columns), spacing: spacing) {
                ForEach(0..<rows * columns, id: \.self) { index in
                    Group {
                        if index < entries.count {
                            let entry = entries[index]
                            let card = entry.card
                            CardThumbnail(imageURL: card.images.small, isOwned: ownedKeys.contains(entry.key))
                                .overlay(alignment: .bottom) {
                                    if let badge = entry.badge { CardBadge(text: badge, color: .gray) }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture { onOpen(card) }
                                .accessibilityLabel("\(card.name) #\(card.number)")
                                .accessibilityAddTraits(.isButton)
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4]))
                        }
                    }
                    .frame(width: cellW, height: cellW / 0.714)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(color)
                .padding(4)
        )
        // Binding shadow on the inner edge, as in a real binder.
        .overlay(alignment: BinderPageSide(pageIndex: page) == .right ? .leading : .trailing) {
            let right = BinderPageSide(pageIndex: page) == .right
            LinearGradient(
                colors: [.black.opacity(0.14), .clear],
                startPoint: right ? .leading : .trailing,
                endPoint: right ? .trailing : .leading
            )
            .frame(width: 16)
            .allowsHitTesting(false)
        }
        .background(Color(.systemBackground))
    }
}

/// Pocket size and page color for the set binder view. Both apply to every set.
private struct SetBinderSettingsSheet: View {
    @Binding var binderSize: SetBinderSize
    @Binding var colorHex: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("Pockets", selection: $binderSize) {
                    ForEach(SetBinderSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                Section("Page Color") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 14) {
                        swatch(hex: "", color: .accentColor, label: "Default")
                        ForEach(Binder.palette, id: \.self) { hex in
                            swatch(hex: hex, color: Color(hex: hex), label: hex)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("Binder Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func swatch(hex: String, color: Color, label: String) -> some View {
        Circle()
            .fill(color)
            .frame(width: 34, height: 34)
            .overlay(Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 1))  // keeps white visible
            .overlay(Circle().stroke(Color.primary, lineWidth: colorHex == hex ? 3 : 0).padding(-3))
            .contentShape(Circle())
            .onTapGesture { colorHex = hex }
            .accessibilityLabel(label)
            .accessibilityAddTraits(colorHex == hex ? [.isButton, .isSelected] : .isButton)
    }
}
