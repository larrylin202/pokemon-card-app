import SwiftUI
import UniformTypeIdentifiers
import SwiftData
import PhotosUI

struct ContentView: View {
    @State private var cameraManager = CameraManager()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @Environment(\.modelContext) private var modelContext
    @AppStorage("autoAddToCollection") private var autoAddToCollection = true
    @AppStorage("autoCreateCollectionOnAdd") private var autoCreateCollectionOnAdd: Bool = true

    /// The scan shown in the popup. It hides itself a few seconds after a scan.
    @State private var result: ScanResult?
    /// Variant buttons are showing; the popup stays up until one is picked.
    @State private var choosingVariant = false
    @State private var hideTask: Task<Void, Never>?
    @State private var presentTask: Task<Void, Never>?

    /// Double Scan: the same card scanned again within 3 seconds counts as its Reverse Holo.
    @AppStorage("doubleScanReverse") private var doubleScanReverse = false
    /// The last scan, to spot a repeat of the same card.
    @State private var lastScan: (cardId: String, date: Date, wasRepeat: Bool)?
    /// A short note shown under the top bar when a scanner setting changes.
    @State private var settingNote: String?
    @State private var noteTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // Live camera view (or dark background on Simulator)
            CameraPreview(session: cameraManager.session)
                .ignoresSafeArea()
                .background(Color.black.opacity(0.85))

            // Main UI Overlay
            VStack {
                // Top status bar
                HStack {
                    PhotosPicker(
                        selection: $selectedPhotoItem,
                        matching: .images,
                        photoLibrary: .shared()
                    ) {
                        Label("Photos", systemImage: "photo.on.rectangle.angled")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial)
                            .clipShape(Capsule())
                    }
                    
                    Spacer()
                    
                    if cameraManager.isProcessing {
                        ProgressView()
                            .padding(8)
                            .background(.ultraThinMaterial)
                            .clipShape(Circle())
                    }
                    
                    Spacer()

                    Toggle(isOn: $doubleScanReverse) {
                        Image(systemName: doubleScanReverse ? "square.on.square.fill" : "square.on.square")
                            .font(.subheadline.bold())
                    }
                    .toggleStyle(.button)
                    .tint(doubleScanReverse ? .purple : .secondary)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .accessibilityLabel("Double Scan for Reverse Holo")

                    Toggle(isOn: $autoAddToCollection) {
                        Label("Auto-Add", systemImage: autoAddToCollection ? "tray.and.arrow.down.fill" : "tray.and.arrow.down")
                            .font(.subheadline.bold())
                    }
                    .toggleStyle(.button)
                    .tint(autoAddToCollection ? .green : .secondary)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Capsule())

                }
                .padding()

                if let settingNote {
                    Text(settingNote)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.horizontal)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()

                // Identified Card & Price Display Card
                if let result {
                    ScanResultPopup(
                        result: result,
                        choosingVariant: choosingVariant,
                        onTap: toggleVariantChooser,
                        onPick: changeVariant
                    )
                    .id(result.id)
                    .padding(.horizontal)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if cameraManager.identifiedCard == nil && !cameraManager.recognizedText.isEmpty && !cameraManager.isProcessing {
                    // Debug / Fallback status readouts
                    Text(cameraManager.recognizedText)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .padding(10)
                        .background(.ultraThinMaterial)
                        .cornerRadius(10)
                        .padding(.horizontal)
                }

                // Shutter Button (For physical device testing)
                Button {
                    cameraManager.captureAndProcessCard()
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 72, height: 72)
                        Circle()
                            .fill(Color.white)
                            .frame(width: 60, height: 60)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 24)
                .disabled(cameraManager.isProcessing)
            }
        }
        // A subtle success buzz whenever a new card is recognized and auto-added
        .sensoryFeedback(.success, trigger: cameraManager.scanCount) { _, _ in
            autoAddToCollection
        }
        .onAppear {
            cameraManager.start()
        }
        .onDisappear {
            cameraManager.stop()
        }
        .onChange(of: cameraManager.scanCount) {
            guard let card = cameraManager.identifiedCard else { return }
            var variant = card.mappedVariants.first ?? .normal

            // Double Scan: a second scan of the same card within 3 seconds is its Reverse Holo.
            // The pair then starts over, so a third scan counts as a normal copy again.
            let now = Date()
            let isRepeat = doubleScanReverse
                && card.mappedVariants.contains(.reverseHolo)
                && lastScan.map { $0.cardId == card.id && !$0.wasRepeat && now.timeIntervalSince($0.date) <= 3 } == true
            if isRepeat {
                variant = .reverseHolo
            }
            lastScan = (card.id, now, isRepeat)

            if autoAddToCollection {
                addToCollection(card, variant: variant)
            }
            present(ScanResult(
                id: cameraManager.scanCount,
                card: card,
                variantPrices: cameraManager.cardVariantPrices,
                fallbackPrice: cameraManager.cardPrice,
                variant: variant,
                added: autoAddToCollection,
                doubleScanned: isRepeat
            ))
        }
        .onChange(of: doubleScanReverse) { _, isOn in
            showNote(isOn
                ? "Double Scan on: scan a card again within 3 seconds to add its Reverse Holo"
                : "Double Scan off")
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run {
                        cameraManager.processCustomImage(image)
                    }
                }
            }
        }
    }

    // MARK: - Scan popup

    /// Shows a new scan. If a popup is already up, it drops away first and the new one
    /// rises in its place, so every scan is easy to notice.
    private func present(_ newResult: ScanResult) {
        presentTask?.cancel()
        hideTask?.cancel()
        presentTask = Task {
            if result != nil {
                withAnimation(.easeIn(duration: 0.18)) {
                    result = nil
                    choosingVariant = false
                }
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
            }
            withAnimation(.spring(duration: 0.35, bounce: 0.25)) {
                result = newResult
            }
            scheduleHide()
        }
    }

    private func showNote(_ text: String) {
        noteTask?.cancel()
        withAnimation(.snappy) { settingNote = text }
        noteTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut) { settingNote = nil }
        }
    }

    /// Hides the popup 3 seconds from now, unless the variant buttons are open.
    private func scheduleHide() {
        hideTask?.cancel()
        guard !choosingVariant else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                result = nil
            }
        }
    }

    private func toggleVariantChooser() {
        guard let result, result.card.mappedVariants.count > 1 else { return }
        withAnimation(.snappy) { choosingVariant.toggle() }
        if choosingVariant {
            hideTask?.cancel()
        } else {
            scheduleHide()
        }
    }

    /// Switches the scanned card to another variant. If it was already added, the copy
    /// moves from the old variant to the new one.
    private func changeVariant(_ variant: CardVariant) {
        guard var current = result else { return }
        if variant != current.variant && current.added {
            OwnedCard.removeCard(cardId: current.card.id, variant: current.variant, in: modelContext)
            addToCollection(current.card, variant: variant)
        }
        current.variant = variant
        withAnimation(.snappy) {
            result = current
            choosingVariant = false
        }
        scheduleHide()
    }

    private func addToCollection(_ card: PokemonCard, variant: CardVariant) {
        let setCode = card.id.components(separatedBy: "-").first ?? ""
        OwnedCard.addCard(
            cardId: card.id,
            setCode: setCode,
            cardNumber: card.number,
            variant: variant,
            in: modelContext
        )
        if autoCreateCollectionOnAdd {
            // Looks up the human-readable name or falls back to uppercase code
            let setName = PokemonAPIService.setLookup[setCode] ?? setCode.uppercased()
            UserCollection.addCollection(setCode: setCode, setName: setName, in: modelContext)
        }
    }
}

/// One scan, as shown in the popup.
struct ScanResult: Equatable {
    let id: Int
    let card: PokemonCard
    let variantPrices: [String: Double]
    let fallbackPrice: Double?
    var variant: CardVariant
    /// The card was added to Owned Cards when it was scanned.
    let added: Bool
    /// The second scan of a Double Scan pair, counted as the Reverse Holo.
    var doubleScanned = false

    var price: Double? { variantPrices[variant.priceKey] ?? (variantPrices.isEmpty ? fallbackPrice : nil) }
}

/// The card found by a scan. Tap it to pick a different variant.
private struct ScanResultPopup: View {
    let result: ScanResult
    let choosingVariant: Bool
    let onTap: () -> Void
    let onPick: (CardVariant) -> Void

    private var variants: [CardVariant] { result.card.mappedVariants }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                CardThumbnail(imageURL: result.card.images.small)
                    .frame(width: 65, height: 90)
                    .shadow(radius: 3)

                VStack(alignment: .leading, spacing: 4) {
                    Text(result.card.name)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Text("#\(result.card.number)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let price = result.price {
                        Text(price, format: .currency(code: "USD"))
                            .font(.title3.bold())
                            .foregroundStyle(.green)
                    } else {
                        Text("No price data")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    if result.doubleScanned {
                        Label("Double Scan", systemImage: "square.on.square.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.purple)
                    } else if result.added {
                        Label("Added", systemImage: "checkmark.circle.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.green)
                    }
                    HStack(spacing: 3) {
                        Text(result.variant.rawValue)
                        if variants.count > 1 {
                            Image(systemName: choosingVariant ? "chevron.down" : "chevron.up")
                        }
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
                }
            }

            if choosingVariant {
                HStack(spacing: 8) {
                    ForEach(variants) { variant in
                        Button {
                            onPick(variant)
                        } label: {
                            Text(variant.rawValue)
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.bordered)
                        .tint(variant == result.variant ? .accentColor : .secondary)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding()
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .contain)
        .accessibilityHint(variants.count > 1 ? "Tap to change the variant" : "")
    }
}
