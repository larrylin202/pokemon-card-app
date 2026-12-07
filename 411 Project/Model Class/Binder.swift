import Foundation
import SwiftData

@Model
final class Binder {
    @Attribute(.unique) var id: UUID
    var name: String
    var rows: Int
    var columns: Int
    var pageCount: Int = 1
    var colorHex: String
    var dateCreated: Date

    /// Only filled slots are stored.
    @Relationship(deleteRule: .cascade, inverse: \BinderSlot.binder)
    var slots: [BinderSlot] = []

    init(
        id: UUID = UUID(),
        name: String,
        rows: Int = 3,
        columns: Int = 3,
        pageCount: Int = 1,
        colorHex: String = Binder.palette[0],
        dateCreated: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.rows = rows
        self.columns = columns
        self.pageCount = pageCount
        self.colorHex = colorHex
        self.dateCreated = dateCreated
    }
}

@Model
final class BinderSlot {
    var page: Int
    var index: Int
    var cardId: String?
    var setCode: String?
    var variantRaw: String?
    @Attribute(.externalStorage) var customImage: Data?
    var binder: Binder?

    init(page: Int, index: Int, cardId: String? = nil, setCode: String? = nil, variantRaw: String? = nil, customImage: Data? = nil) {
        self.page = page
        self.index = index
        self.cardId = cardId
        self.setCode = setCode
        self.variantRaw = variantRaw
        self.customImage = customImage
    }

    var variant: CardVariant? { variantRaw.flatMap(CardVariant.init(rawValue:)) }
}

extension Binder {
    static let sizeRange = 2...7
    static let palette = ["#D94A3D", "#E8913A", "#E9C33B", "#4CAF6A", "#3A8DDE", "#6A5ACD", "#B456C9", "#4A4A4A", "#FFFFFF"]

    /// The binder color is light (white, yellow), so empty slots need dark lines to show.
    var hasLightColor: Bool {
        var value: UInt64 = 0
        Scanner(string: colorHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.7
    }

    var slotsPerPage: Int { rows * columns }

    func slot(page: Int, index: Int) -> BinderSlot? {
        slots.first { $0.page == page && $0.index == index }
    }

    /// Filled slots that would no longer fit if the grid became `rows` × `columns`.
    func slotsDropped(rows: Int, columns: Int) -> [BinderSlot] {
        slots.filter { $0.index >= rows * columns }
    }

    func setCard(page: Int, index: Int, cardId: String, setCode: String, variant: CardVariant, in context: ModelContext) {
        clearSlot(page: page, index: index, in: context)
        let slot = BinderSlot(page: page, index: index, cardId: cardId, setCode: setCode, variantRaw: variant.rawValue)
        context.insert(slot)
        slot.binder = self
    }

    func setCustomImage(page: Int, index: Int, data: Data, in context: ModelContext) {
        clearSlot(page: page, index: index, in: context)
        let slot = BinderSlot(page: page, index: index, customImage: data)
        context.insert(slot)
        slot.binder = self
    }

    /// Moves a slot's card or art to another slot. If that slot is filled, the two swap.
    func moveSlot(fromPage: Int, fromIndex: Int, toPage: Int, toIndex: Int) {
        guard fromPage != toPage || fromIndex != toIndex,
              let moving = slot(page: fromPage, index: fromIndex) else { return }
        let other = slot(page: toPage, index: toIndex)
        moving.page = toPage
        moving.index = toIndex
        other?.page = fromPage
        other?.index = fromIndex
    }

    func clearSlot(page: Int, index: Int, in context: ModelContext) {
        for existing in slots where existing.page == page && existing.index == index {
            context.delete(existing)
        }
    }

    /// Applies a new grid size, deleting slots that no longer fit.
    func resize(rows: Int, columns: Int, in context: ModelContext) {
        for slot in slotsDropped(rows: rows, columns: columns) {
            context.delete(slot)
        }
        self.rows = rows
        self.columns = columns
    }

    /// Removes a page and its slots, shifting later pages down.
    func deletePage(_ page: Int, in context: ModelContext) {
        guard pageCount > 1 else { return }
        for slot in slots {
            if slot.page == page {
                context.delete(slot)
            } else if slot.page > page {
                slot.page -= 1
            }
        }
        pageCount -= 1
    }
}
