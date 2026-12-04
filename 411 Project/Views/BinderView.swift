import SwiftUI
import SwiftData
import PhotosUI
import UIKit

// MARK: - Binder screen

struct BinderView: View {
    @Bindable var binder: Binder

    @Environment(\.modelContext) private var modelContext

    @State private var currentPage = 0
    @State private var pickerTarget: SlotTarget?
    @State private var detailSlot: BinderSlot?
    @State private var photoTarget: SlotTarget?
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showEditor = false
    @State private var confirmDeletePage = false

    struct SlotTarget: Identifiable, Hashable {
        let page: Int
        let index: Int
        var id: String { "\(page)-\(index)" }
    }

    var body: some View {
        VStack(spacing: 8) {
            BinderPager(
                pageCount: binder.pageCount,
                currentPage: $currentPage,
                container: modelContext.container
            ) { page in
                BinderPageView(binder: binder, page: page) { index, action in
                    perform(action, on: SlotTarget(page: page, index: index))
                }
            }
            .id("\(binder.rows)x\(binder.columns)")

            Text("Page \(currentPage + 1) of \(binder.pageCount)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(binder.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("Delete Page", systemImage: "minus.rectangle") {
                    confirmDeletePage = true
                }
                .disabled(binder.pageCount <= 1)
                Spacer()
                Button("Add Page", systemImage: "plus.rectangle") {
                    binder.pageCount += 1
                    save()
                    currentPage = binder.pageCount - 1
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { showEditor = true }
            }
        }
        .confirmationDialog("Delete page \(currentPage + 1)?", isPresented: $confirmDeletePage, titleVisibility: .visible) {
            Button("Delete Page", role: .destructive) {
                let page = currentPage
                currentPage = max(0, page - 1)
                binder.deletePage(page, in: modelContext)
                save()
            }
        } message: {
            let filled = binder.slots.filter { $0.page == currentPage }.count
            Text(filled > 0 ? "\(filled) filled slot\(filled == 1 ? "" : "s") on this page will be removed." : "This page is empty.")
        }
        .sheet(item: $pickerTarget) { target in
            BinderCardPickerSheet { entry, variant, alsoAddToOwned in
                binder.setCard(page: target.page, index: target.index, cardId: entry.id, setCode: entry.setId, variant: variant, in: modelContext)
                if alsoAddToOwned {
                    OwnedCard.addCard(cardId: entry.id, setCode: entry.setId, cardNumber: entry.number, variant: variant, in: modelContext)
                }
                save()
            }
        }
        .sheet(item: $detailSlot) { slot in
            NavigationStack {
                CardDetailLoader(cardId: slot.cardId ?? "", setCode: slot.setCode ?? "")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { detailSlot = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: $showEditor) {
            BinderEditorSheet(binder: binder)
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item, let target = photoTarget else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let jpeg = ImageDownscaler.jpeg(from: data, maxDimension: 800) {
                    binder.setCustomImage(page: target.page, index: target.index, data: jpeg, in: modelContext)
                    save()
                }
                photoItem = nil
                photoTarget = nil
            }
        }
        .onChange(of: binder.pageCount) { _, count in
            if currentPage >= count { currentPage = max(0, count - 1) }
        }
    }

    private func openPhotoPicker(_ target: SlotTarget) {
        photoTarget = target
        showPhotoPicker = true
    }

    private func perform(_ action: BinderSlotAction, on target: SlotTarget) {
        switch action {
        case .addCard:
            pickerTarget = target
        case .customArt:
            openPhotoPicker(target)
        case .viewDetails:
            detailSlot = binder.slot(page: target.page, index: target.index)
        case .remove:
            binder.clearSlot(page: target.page, index: target.index, in: modelContext)
            save()
        }
    }

    private func save() {
        try? modelContext.save()
    }
}

// MARK: - One page of slots

enum BinderSlotAction {
    case addCard, customArt, viewDetails, remove
}

struct BinderPageView: View {
    let binder: Binder
    let page: Int
    let onAction: (Int, BinderSlotAction) -> Void

    @Query private var ownedCards: [OwnedCard]
    @State private var catalog = CardCatalog.shared

    var body: some View {
        let ownedIds = Set(ownedCards.map(\.cardId))
        GeometryReader { geo in
            // Fit the whole grid on screen, keeping the card aspect ratio.
            let spacing: CGFloat = 6
            let maxW = (geo.size.width - spacing * CGFloat(binder.columns - 1)) / CGFloat(binder.columns)
            let maxH = (geo.size.height - spacing * CGFloat(binder.rows - 1)) / CGFloat(binder.rows)
            let cellW = min(maxW, maxH * 0.714)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(cellW), spacing: spacing), count: binder.columns), spacing: spacing) {
                ForEach(0..<binder.slotsPerPage, id: \.self) { index in
                    // A menu opens from the slot that was tapped.
                    Menu {
                        slotMenu(index: index)
                    } label: {
                        slotView(index: index, ownedIds: ownedIds)
                            .frame(width: cellW, height: cellW / 0.714)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .menuOrder(.fixed)
                    .accessibilityLabel("Slot \(index + 1)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(hex: binder.colorHex).opacity(0.18))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(hex: binder.colorHex), lineWidth: 2))
                .padding(4)
        )
        // Binding shadow on the inner edge: left edge for right-hand (odd) pages,
        // right edge for left-hand (even) pages.
        .overlay(alignment: side == .right ? .leading : .trailing) {
            LinearGradient(
                colors: [.black.opacity(0.14), .clear],
                startPoint: side == .right ? .leading : .trailing,
                endPoint: side == .right ? .trailing : .leading
            )
            .frame(width: 16)
            .allowsHitTesting(false)
        }
        .background(Color(.systemBackground))
    }

    private var side: BinderPageSide { BinderPageSide(pageIndex: page) }

    @ViewBuilder
    private func slotMenu(index: Int) -> some View {
        if let slot = binder.slot(page: page, index: index) {
            if slot.cardId != nil {
                Button("View Details", systemImage: "info.circle") { onAction(index, .viewDetails) }
            }
            Button("Replace with Card", systemImage: "rectangle.stack.badge.plus") { onAction(index, .addCard) }
            Button("Replace with Custom Art", systemImage: "photo") { onAction(index, .customArt) }
            Button("Remove", systemImage: "trash", role: .destructive) { onAction(index, .remove) }
        } else {
            Button("Add Card", systemImage: "rectangle.stack.badge.plus") { onAction(index, .addCard) }
            Button("Custom Art", systemImage: "photo") { onAction(index, .customArt) }
        }
    }

    @ViewBuilder
    private func slotView(index: Int, ownedIds: Set<String>) -> some View {
        if let slot = binder.slot(page: page, index: index) {
            if let data = slot.customImage, let image = UIImage(data: data) {
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if let cardId = slot.cardId {
                let owned = ownedIds.contains(cardId)
                CardThumbnail(imageURL: catalog.cardsById[cardId]?.imageURL, isOwned: owned)
                    .overlay(alignment: .bottom) {
                        if !owned { CardBadge(text: "wanted", color: .orange) }
                    }
                    .task {
                        await catalog.load()
                        if let setCode = slot.setCode { await catalog.ensureSetLoaded(setCode) }
                    }
            }
        } else {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
                .overlay(Image(systemName: "plus").foregroundStyle(.tertiary))
        }
    }
}

// MARK: - Image downscaling

enum ImageDownscaler {
    /// Shrinks an image so its longest side is at most `maxDimension` pixels and encodes it as JPEG.
    static func jpeg(from data: Data, maxDimension: CGFloat, quality: CGFloat = 0.8) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}

// MARK: - Card picker for a slot

struct BinderCardPickerSheet: View {
    let onAdd: (SearchIndexEntry, CardVariant, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: SearchIndexEntry?

    var body: some View {
        NavigationStack {
            BrowseView { entry in picked = entry }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .navigationDestination(item: $picked) { entry in
                    VariantChoiceView(entry: entry) { variant, alsoAdd in
                        onAdd(entry, variant, alsoAdd)
                        dismiss()
                    }
                }
        }
    }
}

struct VariantChoiceView: View {
    let entry: SearchIndexEntry
    let onConfirm: (CardVariant, Bool) -> Void

    @State private var variants: [CardVariant] = [.normal]
    @State private var variant: CardVariant = .normal
    @State private var alsoAddToOwned = true

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    CardThumbnail(imageURL: entry.imageURL)
                        .frame(width: 90)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name).font(.headline)
                        Text("\(CardCatalog.shared.setName(entry.setId)) · #\(entry.number)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Picker("Variant", selection: $variant) {
                    ForEach(variants) { Text($0.rawValue).tag($0) }
                }
                Toggle("Also add to Owned Cards", isOn: $alsoAddToOwned)
            }
            Section {
                Button("Add to Binder") { onConfirm(variant, alsoAddToOwned) }
                    .frame(maxWidth: .infinity)
                    .bold()
            }
        }
        .navigationTitle("Add Card")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if let cards = try? await CardCatalog.shared.fullCards(inSet: entry.setId),
               let card = cards.first(where: { $0.id == entry.id }) {
                variants = card.mappedVariants.isEmpty ? [.normal] : card.mappedVariants
                if !variants.contains(variant) { variant = variants[0] }
            }
        }
    }
}

// MARK: - Create / edit sheet

struct BinderEditorSheet: View {
    /// `nil` creates a new binder.
    var binder: Binder?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    @State private var name = ""
    @State private var rows = 3
    @State private var columns = 3
    @State private var colorHex = Binder.palette[0]
    @State private var showResizeWarning = false

    private var droppedCount: Int {
        binder?.slotsDropped(rows: rows, columns: columns).count ?? 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Binder name", text: $name)
                }
                Section("Layout") {
                    Stepper("Rows: \(rows)", value: $rows, in: Binder.sizeRange)
                    Stepper("Columns: \(columns)", value: $columns, in: Binder.sizeRange)
                    preview
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    if droppedCount > 0 {
                        Label("\(droppedCount) filled slot\(droppedCount == 1 ? "" : "s") won't fit this size.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                Section("Color") {
                    HStack {
                        ForEach(Binder.palette, id: \.self) { hex in
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 30, height: 30)
                                .overlay(Circle().stroke(Color.primary, lineWidth: colorHex == hex ? 3 : 0).padding(-3))
                                .onTapGesture { colorHex = hex }
                                .accessibilityLabel(hex)
                                .accessibilityAddTraits(colorHex == hex ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle(binder == nil ? "New Binder" : "Edit Binder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(binder == nil ? "Create" : "Save") {
                        if droppedCount > 0 { showResizeWarning = true } else { commit() }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("Remove Cards?", isPresented: $showResizeWarning) {
                Button("Resize", role: .destructive) { commit() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Shrinking to \(rows)×\(columns) removes \(droppedCount) filled slot\(droppedCount == 1 ? "" : "s") from the binder.")
            }
            .onAppear {
                if let binder {
                    name = binder.name
                    rows = binder.rows
                    columns = binder.columns
                    colorHex = binder.colorHex
                }
            }
        }
    }

    private var preview: some View {
        let cell: CGFloat = 18
        return VStack(spacing: 3) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<columns, id: \.self) { column in
                        let index = row * columns + column
                        let filled = binder?.slots.contains { $0.index == index } ?? false
                        RoundedRectangle(cornerRadius: 2)
                            .fill(filled ? Color(hex: colorHex) : Color(hex: colorHex).opacity(0.25))
                            .frame(width: cell, height: cell / 0.714)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(hex: colorHex), lineWidth: 2))
        .animation(.default, value: rows * 10 + columns)
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let binder {
            binder.name = trimmed
            binder.colorHex = colorHex
            binder.resize(rows: rows, columns: columns, in: modelContext)
        } else {
            modelContext.insert(Binder(name: trimmed, rows: rows, columns: columns, colorHex: colorHex))
        }
        try? modelContext.save()
        dismiss()
    }
}
