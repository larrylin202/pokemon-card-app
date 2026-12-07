import SwiftUI
import SwiftData

@main
struct PokemonCardScannerApp: App {
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system

    let container: ModelContainer = {
        do {
            return try ModelContainer(for: OwnedCard.self, UserCollection.self, Binder.self, BinderSlot.self, WishlistItem.self)
        } catch {
            fatalError("Could not create the data store: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .preferredColorScheme(appearance.colorScheme)
                .task {
                    await DataMigration.runIfNeeded(in: container.mainContext)
                    _ = try? await PokemonAPIService.shared.fetchSetsManifest()
                    DataMigration.repairSetCodes(in: container.mainContext)
                }
        }
        .modelContainer(container)
    }
}
