import Foundation
import SwiftData

/// One-time moves of saved data when the card API changes shape.
///
/// Version 2: the API moved from pokemontcg.io to TCGdex, which renames sets and cards
/// (`sv1` -> `sv01`, `sv1-25` -> `sv01-025`). Saved cards and tracked sets are re-keyed
/// to the new ids using the API's `id_migration.json`.
enum DataMigration {
    static let currentVersion = 2
    private static let versionKey = "dataVersion"

    static func runIfNeeded(in context: ModelContext) async {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: versionKey) < currentVersion else { return }

        let ownedCards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        let collections = (try? context.fetch(FetchDescriptor<UserCollection>())) ?? []

        // Nothing saved yet: nothing to move.
        if ownedCards.isEmpty && collections.isEmpty {
            defaults.set(currentVersion, forKey: versionKey)
            return
        }

        // Cached files may still be in the old format; start clean.
        try? await PokemonAPIService.shared.clearCache()

        guard let setMap = try? await PokemonAPIService.shared.fetchIdMigration(),
              let manifest = try? await PokemonAPIService.shared.fetchSetsManifest() else {
            // Offline or the new API isn't published yet: try again next launch.
            print("⚠️ [DataMigration] Migration data unavailable; will retry next launch.")
            return
        }
        let newSetNames = Dictionary(uniqueKeysWithValues: manifest.map { ($0.id, $0.name) })

        var cardsBySet: [String: [PokemonCard]] = [:]
        func cards(for setCode: String) async -> [PokemonCard]? {
            if let cached = cardsBySet[setCode] { return cached }
            guard let fetched = try? await PokemonAPIService.shared.fetchCards(for: setCode) else { return nil }
            cardsBySet[setCode] = fetched
            return fetched
        }

        var moved = 0, unmatched = 0, failed = false

        for owned in ownedCards {
            // Already a TCGdex card (ids like "sv01-025" whose set is in the manifest and unmapped).
            guard let newSet = setMap[owned.setCode] else { continue }
            guard let newCards = await cards(for: newSet) else { failed = true; continue }

            let oldNumber = normalize(owned.cardNumber)
            guard let match = newCards.first(where: { normalize($0.number) == oldNumber }) else {
                unmatched += 1
                print("⚠️ [DataMigration] No match for \(owned.cardId) in \(newSet)")
                continue
            }

            // Same id under both APIs (e.g. "base1-4"): nothing to move.
            if match.id == owned.cardId { continue }

            let quantity = owned.quantity
            let variant = owned.variant
            let dateAdded = owned.dateAdded
            context.delete(owned)

            if let existing = OwnedCard.checkCardExists(cardId: match.id, variant: variant, in: context) {
                existing.quantity += quantity
            } else {
                context.insert(OwnedCard(
                    cardId: match.id,
                    setCode: newSet,
                    cardNumber: match.number,
                    variant: variant,
                    quantity: quantity,
                    dateAdded: dateAdded
                ))
            }
            moved += 1
        }

        for collection in collections {
            guard let oldSet = collection.setCode, let newSet = setMap[oldSet], newSet != oldSet else { continue }
            let name = newSetNames[newSet] ?? collection.name
            let dateCreated = collection.dateCreated
            let columns = collection.binderColumns, rows = collection.binderRows
            context.delete(collection)
            // Save the delete first: `id` is unique and the new row may reuse it.
            try? context.save()
            if UserCollection.checkForCollection(setCode: newSet, in: context) == nil {
                let renamed = UserCollection(
                    id: newSet, name: name, setCode: newSet, isCustom: false,
                    binderColumns: columns, binderRows: rows,
                    dateCreated: dateCreated
                )
                context.insert(renamed)
            }
        }

        do {
            try context.save()
        } catch {
            print("❌ [DataMigration] Save failed: \(error)")
            return
        }

        print("✅ [DataMigration] Moved \(moved) card record(s); \(unmatched) unmatched.")
        // Retry next launch if a set couldn't be downloaded; unmatched cards are left as they are.
        if !failed {
            defaults.set(currentVersion, forKey: versionKey)
        }
    }

    /// "025" and "25" are the same card number; "TG01" stays "TG1" on both sides.
    private static func normalize(_ number: String) -> String {
        number.replacingOccurrences(of: "(?<![0-9])0+(?=[0-9])", with: "", options: .regularExpression).lowercased()
    }
}
