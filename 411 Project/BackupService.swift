import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Versioned, Codable snapshot of all user data. `Data` fields encode as base64.
nonisolated struct BackupFile: Codable {
    static let currentVersion = 1

    var version: Int = BackupFile.currentVersion
    var exportedAt: Date = Date()
    var ownedCards: [OwnedCardDTO]
    var collections: [CollectionDTO]
    var wishlist: [WishlistDTO]
    var binders: [BinderDTO]

    struct OwnedCardDTO: Codable {
        var cardId: String
        var setCode: String
        var cardNumber: String
        var variant: String
        var variantDetail: String? = nil
        var quantity: Int
        var dateAdded: Date
    }

    struct CollectionDTO: Codable {
        var id: String
        var name: String
        var setCode: String?
        var isCustom: Bool
        var binderColumns: Int
        var binderRows: Int
        var dateCreated: Date
    }

    struct WishlistDTO: Codable {
        var cardId: String
        var setCode: String
        var dateAdded: Date
    }

    struct BinderDTO: Codable {
        var id: UUID
        var name: String
        var rows: Int
        var columns: Int
        var pageCount: Int
        var colorHex: String
        var dateCreated: Date
        var slots: [SlotDTO]
    }

    struct SlotDTO: Codable {
        var page: Int
        var index: Int
        var cardId: String?
        var setCode: String?
        var variantRaw: String?
        /// JPEG custom art, base64 in JSON.
        var customImage: Data?
    }
}

enum BackupError: LocalizedError {
    case unsupportedVersion(Int)
    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let v): return "This backup was made by a newer version of the app (format v\(v))."
        }
    }
}

@MainActor
enum BackupService {
    static func makeBackup(context: ModelContext) throws -> BackupFile {
        let owned = try context.fetch(FetchDescriptor<OwnedCard>())
        let collections = try context.fetch(FetchDescriptor<UserCollection>())
        let wishlist = try context.fetch(FetchDescriptor<WishlistItem>())
        let binders = try context.fetch(FetchDescriptor<Binder>())

        return BackupFile(
            ownedCards: owned.map {
                .init(cardId: $0.cardId, setCode: $0.setCode, cardNumber: $0.cardNumber, variant: $0.variant.rawValue, variantDetail: $0.variantDetail, quantity: $0.quantity, dateAdded: $0.dateAdded)
            },
            collections: collections.map {
                .init(id: $0.id, name: $0.name, setCode: $0.setCode, isCustom: $0.isCustom, binderColumns: $0.binderColumns, binderRows: $0.binderRows, dateCreated: $0.dateCreated)
            },
            wishlist: wishlist.map { .init(cardId: $0.cardId, setCode: $0.setCode, dateAdded: $0.dateAdded) },
            binders: binders.map { binder in
                .init(
                    id: binder.id, name: binder.name, rows: binder.rows, columns: binder.columns,
                    pageCount: binder.pageCount, colorHex: binder.colorHex, dateCreated: binder.dateCreated,
                    slots: binder.slots.map {
                        .init(page: $0.page, index: $0.index, cardId: $0.cardId, setCode: $0.setCode, variantRaw: $0.variantRaw, customImage: $0.customImage)
                    }
                )
            }
        )
    }

    static func encode(_ backup: BackupFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    static func decode(_ data: Data) throws -> BackupFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupFile.self, from: data)
        guard backup.version <= BackupFile.currentVersion else { throw BackupError.unsupportedVersion(backup.version) }
        return backup
    }

    /// Deletes every user record.
    /// Per-object deletes: SwiftData's batch `delete(model:)` fails on the Binder ↔ BinderSlot relationship.
    static func deleteAll(context: ModelContext) throws {
        try context.fetch(FetchDescriptor<BinderSlot>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<Binder>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<WishlistItem>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<OwnedCard>()).forEach(context.delete)
        try context.fetch(FetchDescriptor<UserCollection>()).forEach(context.delete)
        try context.save()
    }

    /// Replaces all user data with the backup's contents.
    static func restore(_ backup: BackupFile, context: ModelContext) throws {
        try deleteAll(context: context)

        for dto in backup.ownedCards {
            context.insert(OwnedCard(
                cardId: dto.cardId, setCode: dto.setCode, cardNumber: dto.cardNumber,
                variant: CardVariant(rawValue: dto.variant) ?? .normal, variantDetail: dto.variantDetail, quantity: dto.quantity, dateAdded: dto.dateAdded
            ))
        }
        for dto in backup.collections {
            context.insert(UserCollection(
                id: dto.id, name: dto.name, setCode: dto.setCode, isCustom: dto.isCustom,
                binderColumns: dto.binderColumns, binderRows: dto.binderRows, dateCreated: dto.dateCreated
            ))
        }
        for dto in backup.wishlist {
            context.insert(WishlistItem(cardId: dto.cardId, setCode: dto.setCode, dateAdded: dto.dateAdded))
        }
        for dto in backup.binders {
            let binder = Binder(id: dto.id, name: dto.name, rows: dto.rows, columns: dto.columns, pageCount: dto.pageCount, colorHex: dto.colorHex, dateCreated: dto.dateCreated)
            context.insert(binder)
            for slotDTO in dto.slots {
                let slot = BinderSlot(page: slotDTO.page, index: slotDTO.index, cardId: slotDTO.cardId, setCode: slotDTO.setCode, variantRaw: slotDTO.variantRaw, customImage: slotDTO.customImage)
                context.insert(slot)
                slot.binder = binder
            }
        }
        try context.save()
    }

    /// CSV of owned cards: name, set, number, variant, qty, price.
    static func makeCSV(container: ModelContainer) async throws -> Data {
        let context = container.mainContext
        let owned = try context.fetch(FetchDescriptor<OwnedCard>())
            .sorted { ($0.setCode, $0.cardNumber) < ($1.setCode, $1.cardNumber) }
        let catalog = CardCatalog.shared
        await catalog.load()

        var namesBySet: [String: [String: String]] = [:]
        var pricesBySet: [String: [String: [String: Double]]] = [:]
        for setCode in Set(owned.map(\.setCode)) {
            let cards = (try? await catalog.fullCards(inSet: setCode)) ?? []
            namesBySet[setCode] = Dictionary(cards.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            pricesBySet[setCode] = await catalog.prices(forSet: setCode)
        }

        var lines = ["Name,Set,Set Code,Number,Variant,Quantity,Price"]
        for card in owned {
            let name = namesBySet[card.setCode]?[card.cardId] ?? catalog.cardsById[card.cardId]?.name ?? card.cardId
            let price = CardCatalog.price(number: card.cardNumber, variant: card.variant, in: pricesBySet[card.setCode] ?? [:])
            lines.append([
                csvField(name), csvField(catalog.setName(card.setCode)), csvField(card.setCode),
                csvField(card.cardNumber), csvField(CardPrinting(variant: card.variant, detail: card.variantDetail, isMaster: true).label), String(card.quantity),
                price.map { String(format: "%.2f", $0) } ?? ""
            ].joined(separator: ","))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static var fileDateStamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}

/// Builds the JSON backup when the share sheet asks for it, so it's always current.
nonisolated struct BackupJSONExport: Transferable {
    let container: ModelContainer

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let data = try await MainActor.run {
                try BackupService.encode(BackupService.makeBackup(context: item.container.mainContext))
            }
            let url = try await writeTemp(data, name: "CardCollection-Backup-\(MainActor.run { BackupService.fileDateStamp }).json")
            return SentTransferredFile(url)
        }
    }
}

nonisolated struct BackupCSVExport: Transferable {
    let container: ModelContainer

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            let data = try await BackupService.makeCSV(container: item.container)
            let url = try await writeTemp(data, name: "CardCollection-\(MainActor.run { BackupService.fileDateStamp }).csv")
            return SentTransferredFile(url)
        }
    }
}

nonisolated private func writeTemp(_ data: Data, name: String) async throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try data.write(to: url, options: .atomic)
    return url
}
