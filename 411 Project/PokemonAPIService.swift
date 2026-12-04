import Foundation

actor PokemonAPIService {
    static let shared = PokemonAPIService()
    
    // Synchronously readable dictionary: [setCode: setName]
    // Accessible on the main thread without needing async/await
    @MainActor static var setLookup: [String: String] = [:]

    // Replace with your GitHub Pages base URL
    private let baseURL = "https://larrylin202.github.io/pokemon-card-api/api_data"
    private let fileManager = FileManager.default
    private let oneDay: TimeInterval = 86_400

    private var cacheDirectory: URL {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    // In-memory list of all sets
    private(set) var sets: [SetManifestItem] = []

    // MARK: - Sets Manifest (Permanent Cache)
    func fetchSetsManifest() async throws -> [SetManifestItem] {
        let url = URL(string: "\(baseURL)/sets_manifest.json")!
        let data = try await fetchWithCache(from: url, localFilename: "sets_manifest.json", maxAge: oneDay)
        let decoded = try JSONDecoder().decode([SetManifestItem].self, from: data)

        // Cache sets in memory
        self.sets = decoded

        // Populate the static lookup dictionary on the main thread
        await MainActor.run {
            Self.setLookup = Dictionary(uniqueKeysWithValues: decoded.map { ($0.id, $0.name) })
        }

        return decoded
    }

    // MARK: - Individual Set Cards (Permanent Cache)
    func fetchCards(for setCode: String) async throws -> [PokemonCard] {
        let url = URL(string: "\(baseURL)/sets/\(setCode).json")!
        let data = try await fetchWithCache(from: url, localFilename: "\(setCode).json", maxAge: oneDay)
        return try JSONDecoder().decode([PokemonCard].self, from: data)
    }

    // MARK: - Search Index (Permanent Cache, with per-set fallback)
    /// Number of newest sets used to build the index when `search_index.json` is not published yet.
    static let fallbackIndexSetCount = 12

    /// Fetches `search_index.json`. If the file is missing (404 / decode error), builds the index
    /// from the per-set files of the newest sets instead. The second value is `true` when the
    /// returned index is the complete published one.
    func fetchSearchIndex() async throws -> (entries: [SearchIndexEntry], isComplete: Bool) {
        let url = URL(string: "\(baseURL)/search_index.json")!
        if let data = try? await fetchWithCache(from: url, localFilename: "search_index.json", maxAge: oneDay),
           let decoded = try? JSONDecoder().decode([SearchIndexEntry].self, from: data) {
            return (decoded, true)
        }

        print("⚠️ [SearchIndex] search_index.json unavailable. Building from newest set files.")
        let manifest = sets.isEmpty ? try await fetchSetsManifest() : sets
        let newest = manifest
            .sorted { $0.releaseDate > $1.releaseDate }
            .prefix(Self.fallbackIndexSetCount)

        var entries: [SearchIndexEntry] = []
        try await withThrowingTaskGroup(of: [SearchIndexEntry].self) { group in
            for set in newest {
                group.addTask {
                    let cards = (try? await self.fetchCards(for: set.id)) ?? []
                    return cards.map { SearchIndexEntry(card: $0, setId: set.id) }
                }
            }
            for try await chunk in group { entries.append(contentsOf: chunk) }
        }
        return (entries, false)
    }

    // MARK: - Daily Cached Prices with Offline Fallback
    func fetchPrices(for setCode: String) async throws -> [String: [String: Double]] {
        let filename = "\(setCode)_prices.json"
        let url = URL(string: "\(baseURL)/prices/\(filename)")!
        let data = try await fetchWithCache(from: url, localFilename: filename, maxAge: oneDay)
        return try JSONDecoder().decode([String: [String: Double]].self, from: data)
    }
    
    // MARK: - Old pokemontcg.io set id -> TCGdex set id (one-time data migration)
    func fetchIdMigration() async throws -> [String: String] {
        let url = URL(string: "\(baseURL)/id_migration.json")!
        let data = try await fetchWithCache(from: url, localFilename: "id_migration.json", maxAge: oneDay)
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    // MARK: - Permanent Caching Helper (Manifests & Cards)
    private func fetchWithCache(from url: URL, localFilename: String, maxAge: TimeInterval) async throws -> Data {
        let fileURL = cacheDirectory.appendingPathComponent(localFilename)

        // 1. Fresh copy on disk? Use it and skip the network.
        if isCacheValid(at: fileURL, maxAge: maxAge),
           let cached = try? Data(contentsOf: fileURL) {
            return cached
        }

        // 2. Stale or missing: download a new copy and save it.
        do {
            // This method is the cache. Skip URLSession's HTTP cache, which would otherwise
            // hand back a stale copy for up to 10 minutes (GitHub Pages' max-age).
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            try? data.write(to: fileURL)
            return data
        } catch {
            // 3. Offline: an old copy is better than nothing.
            if let cached = try? Data(contentsOf: fileURL) {
                return cached
            }
            throw error
        }
    }

    // MARK: - Timestamp Verification Helper
    private func isCacheValid(at fileURL: URL, maxAge: TimeInterval) -> Bool {
        guard let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
              let modificationDate = attributes[.modificationDate] as? Date else {
            return false
        }
        return Date().timeIntervalSince(modificationDate) < maxAge
    }
    
    // MARK: - Cache Management
    func clearCache() throws {
        // 1. Clear files stored in the caches directory
        let fileURLs = try fileManager.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
        
        for url in fileURLs where url.pathExtension == "json" {
            try fileManager.removeItem(at: url)
        }
        
        // 2. Clear in-memory manifests
        self.sets = []
        
        Task { @MainActor in
            Self.setLookup = [:]
        }
        
        print("🧹 [PokemonAPIService] All cached JSON manifests and card data cleared.")
    }
}
