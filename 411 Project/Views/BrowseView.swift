import SwiftUI
import SwiftData

enum BrowseFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case owned = "Owned"
    case missing = "Missing"
    case wishlist = "Wishlist"
    var id: String { rawValue }
}

/// Every card, grouped by set (newest first) with pinned headers.
/// Pass `onPick` to use it as a card picker (e.g. for binder slots).
struct BrowseView: View {
    var onPick: ((SearchIndexEntry) -> Void)? = nil

    @Query private var ownedCards: [OwnedCard]
    @Query private var wishlist: [WishlistItem]

    @State private var catalog = CardCatalog.shared
    @State private var searchText = ""
    @State private var debouncedSearch = ""
    @State private var filter: BrowseFilter = .all

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)

    private var ownedIds: Set<String> { Set(ownedCards.map(\.cardId)) }
    private var wishlistIds: Set<String> { Set(wishlist.map(\.cardId)) }

    private struct SetSection: Identifiable {
        let info: SetManifestItem
        let cards: [SearchIndexEntry]
        var id: String { info.id }
    }

    private var sections: [SetSection] {
        let owned = ownedIds
        let wished = wishlistIds
        let include: (SearchIndexEntry) -> Bool = { entry in
            switch filter {
            case .all: return true
            case .owned: return owned.contains(entry.id)
            case .missing: return !owned.contains(entry.id)
            case .wishlist: return wished.contains(entry.id)
            }
        }

        if !debouncedSearch.isEmpty {
            let grouped = Dictionary(grouping: catalog.search(debouncedSearch).filter(include), by: \.setId)
            return catalog.sets.compactMap { set in
                grouped[set.id].map { SetSection(info: set, cards: $0) }
            }
        }

        return catalog.sets.compactMap { set in
            let cards = catalog.cards(inSet: set.id).filter(include)
            // In "All", keep empty (not yet loaded) sets so their headers can trigger lazy loading.
            if cards.isEmpty && (filter != .all || catalog.isIndexComplete) { return nil }
            return SetSection(info: set, cards: cards)
        }
    }

    var body: some View {
        ScrollView {
            filterChips
                .padding(.horizontal)
                .padding(.top, 4)

            if !catalog.isLoaded {
                ProgressView("Loading cards...")
                    .padding(.top, 40)
            } else {
                let sections = sections
                if sections.isEmpty {
                    ContentUnavailableView.search(text: debouncedSearch)
                        .padding(.top, 40)
                }
                LazyVGrid(columns: columns, spacing: 12, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.cards) { entry in
                                cardCell(entry)
                            }
                        } header: {
                            header(for: section.info, count: section.cards.count)
                                .task { await catalog.ensureSetLoaded(section.info.id) }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
        .navigationTitle(onPick == nil ? "Browse" : "Pick a Card")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Name, number or set")
        .task { await catalog.load() }
        .task(id: searchText) {
            if !searchText.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            debouncedSearch = searchText.trimmingCharacters(in: .whitespaces)
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BrowseFilter.allCases) { option in
                    Button {
                        filter = option
                    } label: {
                        Text(option.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(filter == option ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                            .foregroundStyle(filter == option ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private func header(for set: SetManifestItem, count: Int) -> some View {
        let label = HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(set.name).font(.headline)
                Text("\(set.id.uppercased()) · \(set.releaseDate)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if onPick == nil {
                Image(systemName: "chevron.right")
                    .font(.caption.bold())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .background(.bar)

        if onPick == nil {
            NavigationLink {
                SetDetailView(setId: set.id, setName: set.name)
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            label
        }
    }

    @ViewBuilder
    private func cardCell(_ entry: SearchIndexEntry) -> some View {
        let isOwned = ownedIds.contains(entry.id)
        let cell = VStack(spacing: 4) {
            CardThumbnail(imageURL: entry.imageURL, isOwned: isOwned)
                .overlay(alignment: .topTrailing) {
                    if wishlistIds.contains(entry.id) {
                        Image(systemName: "heart.fill")
                            .font(.caption)
                            .foregroundStyle(.pink)
                            .padding(4)
                    }
                }
            Text("#\(entry.number)")
                .font(.caption2.bold())
                .foregroundStyle(isOwned ? .primary : .secondary)
            if !debouncedSearch.isEmpty {
                Text(entry.name)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }

        if let onPick {
            Button { onPick(entry) } label: { cell }
                .buttonStyle(.plain)
        } else {
            NavigationLink {
                CardDetailLoader(cardId: entry.id, setCode: entry.setId)
            } label: { cell }
                .buttonStyle(.plain)
        }
    }
}
