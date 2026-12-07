import Foundation
import SwiftData

/// One-time moves of saved data when the card API changes shape.
///
/// Version 2: the API moved from pokemontcg.io to TCGdex, which renames sets and cards
/// (`sv1` -> `sv01`, `sv1-25` -> `sv01-025`). Saved cards and tracked sets are re-keyed
/// to the new ids using the API's `id_migration.json`.
///
/// Version 3: binder slots and wishlist items are re-keyed too (version 2 missed them).
/// Every step skips records that already use TCGdex ids, so running it again is safe.
enum DataMigration {
    static let currentVersion = 3
    private static let versionKey = "dataVersion"

    /// Fixes cards saved under the wrong set. Scanned cards from sets whose id has a dash
    /// ("30th-c-021" in "30th-c") were saved under the part before the first dash ("30th"),
    /// so their details could not load. Also tracks the right set if the wrong one was tracked.
    /// Cheap, and safe to run on every launch.
    static func repairSetCodes(in context: ModelContext) {
        let ownedCards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        var wrongToRight: [String: String] = [:]
        for owned in ownedCards where owned.cardId.contains("-") {
            let setId = PokemonCard.setId(fromCardId: owned.cardId)
            guard owned.setCode != setId else { continue }
            wrongToRight[owned.setCode] = setId
            owned.setCode = setId
        }
        guard !wrongToRight.isEmpty else { return }

        for (wrong, right) in wrongToRight where UserCollection.checkForCollection(setCode: wrong, in: context) != nil {
            let name = PokemonAPIService.setLookup[right] ?? right.uppercased()
            UserCollection.addCollection(setCode: right, setName: name, in: context)
        }
        try? context.save()
        print("✅ [DataMigration] Moved cards to their right sets: \(wrongToRight)")
    }

    static func runIfNeeded(in context: ModelContext) async {
        let defaults = UserDefaults.standard
        guard defaults.integer(forKey: versionKey) < currentVersion else { return }

        let ownedCards = (try? context.fetch(FetchDescriptor<OwnedCard>())) ?? []
        let collections = (try? context.fetch(FetchDescriptor<UserCollection>())) ?? []
        let slots = ((try? context.fetch(FetchDescriptor<BinderSlot>())) ?? []).filter { $0.cardId != nil }
        let wishlist = (try? context.fetch(FetchDescriptor<WishlistItem>())) ?? []

        // Nothing saved yet: nothing to move.
        if ownedCards.isEmpty && collections.isEmpty && slots.isEmpty && wishlist.isEmpty {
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

        /// The TCGdex card for an old card id, or nil when it has nothing to move
        /// (already a TCGdex id, or no card with that number in the new set).
        func newCard(oldId: String, oldSet: String) async -> (card: PokemonCard, setCode: String)? {
            guard let newSet = setMap[oldSet] else { return nil }
            guard let newCards = await cards(for: newSet) else { failed = true; return nil }
            // Old ids are "<set>-<number>", e.g. "me5-2".
            let number = oldId.hasPrefix(oldSet + "-")
                ? String(oldId.dropFirst(oldSet.count + 1))
                : String(oldId.split(separator: "-").last ?? "")
            guard let match = newCards.first(where: { normalize($0.number) == normalize(number) }) else {
                unmatched += 1
                print("⚠️ [DataMigration] No match for \(oldId) in \(newSet)")
                return nil
            }
            return match.id == oldId ? nil : (match, newSet)
        }

        for slot in slots {
            guard let oldId = slot.cardId, let oldSet = slot.setCode,
                  let moveTo = await newCard(oldId: oldId, oldSet: oldSet) else { continue }
            slot.cardId = moveTo.card.id
            slot.setCode = moveTo.setCode
            moved += 1
        }

        for item in wishlist {
            guard let moveTo = await newCard(oldId: item.cardId, oldSet: item.setCode) else { continue }
            let card = moveTo.card, newSet = moveTo.setCode
            let dateAdded = item.dateAdded
            context.delete(item)
            // Save the delete first: `cardId` is unique and the new row may reuse it.
            try? context.save()
            if WishlistItem.find(cardId: card.id, in: context) == nil {
                context.insert(WishlistItem(cardId: card.id, setCode: newSet, dateAdded: dateAdded))
            }
            moved += 1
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
