import SwiftUI
import SwiftData
import UniformTypeIdentifiers

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    
    var id: String { rawValue }
    
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @AppStorage("autoCreateCollectionOnAdd") private var autoCreateCollectionOnAdd: Bool = true
    @State private var showingResetAlert = false
    @State private var showingResetConfirmation = false
    @State private var showingImporter = false
    @State private var pendingImport: BackupFile?
    @State private var showingImportConfirm = false
    @State private var backupMessage: String?
    
    var body: some View {
        Form {
            Section(header: Text("Appearance")) {
                Picker("Theme", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { theme in
                        Text(theme.rawValue).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
            }
            
            Section("Collection Management") {
                Toggle("Auto-Track New Sets", isOn: $autoCreateCollectionOnAdd)
                Text("Automatically adds a set to your Collections list when you add or scan a card from that set.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            Section {
                ShareLink(
                    item: BackupJSONExport(container: modelContext.container),
                    preview: SharePreview("Card Collection Backup", image: Image(systemName: "doc.text"))
                ) {
                    Label("Export JSON", systemImage: "square.and.arrow.up")
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("Import JSON", systemImage: "square.and.arrow.down")
                }
                ShareLink(
                    item: BackupCSVExport(container: modelContext.container),
                    preview: SharePreview("Owned Cards CSV", image: Image(systemName: "tablecells"))
                ) {
                    Label("Export CSV", systemImage: "tablecells")
                }
            } header: {
                Text("Backup")
            } footer: {
                Text("JSON backups include owned cards, collections, wishlist and binders with custom art. Importing replaces all current data.")
            }

            Section(header: Text("Support me!")) {
                if let url = URL(string: "https://ko-fi.com/haywiyre") {
                    Link(destination: url) {
                        HStack {
                            Image(systemName: "cup.and.saucer.fill")
                            Text("Leave a donation!")
                        }
                    }
                }
            }
            
            Section("Developer") {
                NavigationLink("API Test") { APITestView() }
            }
            
            Section {
                Button(role: .destructive) {
                    showingResetAlert = true
                } label: {
                    Label("Reset All Data", systemImage: "trash.fill")
                }
            } header: {
                Text("Danger Zone")
            } footer: {
                // The last thing on the page, below every section, so nothing covers it.
                Text("Beta 1.0.0")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
            }
        }
        .navigationTitle("Settings")
        .confirmationDialog(
            "Reset All Data?",
            isPresented: $showingResetAlert,
            titleVisibility: .visible
        ) {
            Button("Erase All Cards & Settings", role: .destructive) {
                Task {
                    await resetAllUserData()
                    showingResetConfirmation = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete all scanned cards, created collections, cached files, and custom settings. This cannot be undone.")
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                pendingImport = try BackupService.decode(Data(contentsOf: url))
                showingImportConfirm = true
            } catch {
                backupMessage = "Import failed: \(error.localizedDescription)"
            }
        }
        .confirmationDialog("Replace All Data?", isPresented: $showingImportConfirm, titleVisibility: .visible, presenting: pendingImport) { backup in
            Button("Replace with Backup", role: .destructive) {
                do {
                    try BackupService.restore(backup, context: modelContext)
                    backupMessage = "Imported \(backup.ownedCards.count) owned cards, \(backup.binders.count) binders and \(backup.wishlist.count) wishlist items."
                } catch {
                    backupMessage = "Import failed: \(error.localizedDescription)"
                }
                pendingImport = nil
            }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: { backup in
            Text("This backup from \(backup.exportedAt.formatted(date: .abbreviated, time: .shortened)) has \(backup.ownedCards.count) owned cards, \(backup.collections.count) collections, \(backup.wishlist.count) wishlist items and \(backup.binders.count) binders. Your current data will be deleted.")
        }
        .alert("Backup", isPresented: Binding(get: { backupMessage != nil }, set: { if !$0 { backupMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(backupMessage ?? "")
        }
        .alert("Data Reset Complete", isPresented: $showingResetConfirmation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The app has been restored to its default state.")
        }
    }
    
    @MainActor
    private func resetAllUserData() async {
        // 1. Wipe SwiftData Entities
        do {
            try BackupService.deleteAll(context: modelContext)
            print(" SwiftData records erased.")
        } catch {
            print("❌ Failed to delete SwiftData models: \(error.localizedDescription)")
        }

        // 2. Reset UserDefaults / AppStorage
        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        // Restore default state values immediately
        appearance = .system
        autoCreateCollectionOnAdd = true

        // 3. Clear Cached Files and API Lookups
        do {
            try await PokemonAPIService.shared.clearCache()
        } catch {
            print("⚠️ Failed to remove cache directory files: \(error.localizedDescription)")
        }
    }
}

//#Preview {
//    NavigationStack {
//        SettingsView()
//    }
//}
