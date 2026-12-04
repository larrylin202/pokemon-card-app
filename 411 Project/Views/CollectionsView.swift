import SwiftUI
import SwiftData

struct CollectionsView: View {
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \UserCollection.dateCreated, order: .reverse)
    private var collections: [UserCollection]
    @Query(sort: \Binder.dateCreated, order: .reverse)
    private var binders: [Binder]
    @Query private var ownedCards: [OwnedCard]
    @Query private var wishlist: [WishlistItem]

    @State private var catalog = CardCatalog.shared
    @State private var isShowingAddSheet = false
    @State private var isShowingNewBinder = false

    private var setCollections: [UserCollection] {
        collections.filter { $0.setCode != nil }
    }

    /// Distinct owned card ids per set code.
    private var ownedCountBySet: [String: Int] {
        Dictionary(grouping: ownedCards, by: \.setCode).mapValues { Set($0.map(\.cardId)).count }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        OwnedCardsView()
                    } label: {
                        Label("Owned Cards", systemImage: "book.pages")
                    }
                    NavigationLink {
                        WishlistView()
                    } label: {
                        HStack {
                            Label("Wishlist", systemImage: "heart")
                            Spacer()
                            Text("\(wishlist.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Binders") {
                    ForEach(binders) { binder in
                        NavigationLink {
                            BinderView(binder: binder)
                        } label: {
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color(hex: binder.colorHex))
                                    .frame(width: 22, height: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(binder.name)
                                    Text("\(binder.rows)×\(binder.columns) · \(binder.pageCount) page\(binder.pageCount == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for index in indexSet {
                            modelContext.delete(binders[index])
                        }
                        try? modelContext.save()
                    }

                    Button {
                        isShowingNewBinder = true
                    } label: {
                        Label("New Binder", systemImage: "plus")
                    }
                }

                Section("My Sets") {
                    ForEach(setCollections) { collection in
                        let setCode = collection.setCode ?? collection.id
                        NavigationLink {
                            SetDetailView(
                                setId: setCode,
                                setName: collection.name
                            )
                        } label: {
                            setRow(name: collection.name, setCode: setCode)
                        }
                    }
                    .onDelete { indexSet in
                        let rows = setCollections
                        for index in indexSet {
                            modelContext.delete(rows[index])
                        }
                        try? modelContext.save()
                    }

                    Button {
                        isShowingAddSheet = true
                    } label: {
                        Label("Add a Collection", systemImage: "plus")
                    }
                }
            }
            .navigationTitle("Collections")
            .sheet(isPresented: $isShowingAddSheet) {
                AddCollectionSheet()
                    .modelContext(modelContext)
            }
            .sheet(isPresented: $isShowingNewBinder) {
                BinderEditorSheet()
            }
            .task { await catalog.load() }
        }
    }

    @ViewBuilder
    private func setRow(name: String, setCode: String) -> some View {
        let owned = ownedCountBySet[setCode] ?? 0
        let total = catalog.set(setCode)?.total ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name)
                Spacer()
                Text(total > 0 ? "\(owned) / \(total)" : "\(owned)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(min(owned, max(total, 1))), total: Double(max(total, 1)))
                .tint(total > 0 && owned >= total ? .green : .accentColor)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    CollectionsView()
        .modelContainer(for: [OwnedCard.self, UserCollection.self, Binder.self, BinderSlot.self, WishlistItem.self], inMemory: true)
}
