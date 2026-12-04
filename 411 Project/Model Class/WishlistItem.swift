import Foundation
import SwiftData

@Model
final class WishlistItem {
    @Attribute(.unique) var cardId: String
    var setCode: String
    var dateAdded: Date

    init(cardId: String, setCode: String, dateAdded: Date = Date()) {
        self.cardId = cardId
        self.setCode = setCode
        self.dateAdded = dateAdded
    }
}

extension WishlistItem {
    static func find(cardId: String, in context: ModelContext) -> WishlistItem? {
        var descriptor = FetchDescriptor<WishlistItem>(
            predicate: #Predicate<WishlistItem> { $0.cardId == cardId }
        )
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    static func toggle(cardId: String, setCode: String, in context: ModelContext) {
        if let existing = find(cardId: cardId, in: context) {
            context.delete(existing)
        } else {
            context.insert(WishlistItem(cardId: cardId, setCode: setCode))
        }
    }

    static func remove(cardId: String, in context: ModelContext) {
        if let existing = find(cardId: cardId, in: context) {
            context.delete(existing)
        }
    }
}
