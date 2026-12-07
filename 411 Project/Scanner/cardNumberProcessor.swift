//
//  DataProcessor.swift
//  411 Project
//
//  Created by Larry on 9/1/26.
//

import Foundation
// Consider importing NaturalLanguage for other language cards?
// For now, just work with English

struct SetManifestItem: Codable, Identifiable {
    let id: String
    let name: String
    let printedTotal: Int
    let total: Int
    let releaseDate: String
}

struct CardImage: Codable, Equatable {
    let small: String
    let large: String?
}

struct PokemonCard: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let number: String
    let images: CardImage
    let availableVariants: [String]? // e.g. ["normal", "reverseHolofoil"]
    /// Every printing of the card (stamps, cosmos foils, jumbos...). Missing in older data.
    var variantDetails: [VariantDetail]? = nil
    
    // Helper to map API strings to your CardVariant enum
    var mappedVariants: [CardVariant] {
        guard let availableVariants, !availableVariants.isEmpty else {
            return [.normal] // fallback
        }
        return availableVariants.compactMap { variantString in
            switch variantString {
            case "normal": return .normal
            case "holofoil": return .holo
            case "reverseHolofoil": return .reverseHolo
            case "1stEditionHolofoil": return .firstEdition
            default: return nil
            }
        }
    }

    /// Every printing of the card. Plain printings come first, in the order of `CardVariant`.
    var printings: [CardPrinting] {
        guard let variantDetails, !variantDetails.isEmpty else {
            return mappedVariants.map { CardPrinting(variant: $0, detail: nil, isMaster: true) }
        }
        var seen = Set<String>()
        let all = variantDetails.map(\.printing).filter { seen.insert($0.id).inserted }
        // A card that only exists as special printings (staff promos and such) still counts.
        let anyMaster = all.contains(where: \.isMaster)
        return all
            .map { anyMaster ? $0 : CardPrinting(variant: $0.variant, detail: $0.detail, isMaster: true) }
            .sorted { a, b in
                let ai = CardVariant.allCases.firstIndex(of: a.variant)!, bi = CardVariant.allCases.firstIndex(of: b.variant)!
                if a.isMaster != b.isMaster { return a.isMaster }
                if ai != bi { return ai < bi }
                return (a.detail == nil ? 0 : 1) < (b.detail == nil ? 0 : 1)
            }
    }

    var masterPrintings: [CardPrinting] { printings.filter(\.isMaster) }

    /// The set this card belongs to, such as "30th-c" for "30th-c-021".
    var setId: String { Self.setId(fromCardId: id) }

    /// A TCGdex card id is "{setId}-{number}". Set ids can contain dashes themselves
    /// ("30th-c", "tk-xy-latio"), so only the last part is the number.
    static func setId(fromCardId cardId: String) -> String {
        guard let dash = cardId.lastIndex(of: "-") else { return cardId }
        return String(cardId[..<dash])
    }
}

/// One printing from TCGdex `variants_detailed`, as written by the card API.
struct VariantDetail: Codable, Equatable {
    let type: String          // normal | reverse | holo
    var subtype: String? = nil   // unlimited, shadowless, 1999-2000-copyright...
    var size: String? = nil      // jumbo (missing for standard size)
    var stamp: [String]? = nil   // 1st-edition, set-logo, staff, pokemon-center...
    var foil: String? = nil      // cosmos...

    var printing: CardPrinting {
        let stamps = stamp ?? []
        let firstEdition = stamps.contains("1st-edition")
        let variant: CardVariant = firstEdition ? .firstEdition
            : type == "holo" ? .holo
            : type == "reverse" ? .reverseHolo
            : .normal
        let extraStamps = stamps.filter { $0 != "1st-edition" }
        // 1st Edition cards are always shadowless, so that subtype adds nothing.
        let shownSubtype = (subtype == "unlimited" || firstEdition) ? nil : subtype
        var parts: [String] = []
        if let shownSubtype { parts.append(shownSubtype) }
        parts += extraStamps
        if let foil { parts.append(foil) }
        if let size { parts.append(size) }
        let isMaster = size == nil && foil == nil && extraStamps.isEmpty
        return CardPrinting(variant: variant, detail: parts.isEmpty ? nil : parts.joined(separator: "+"), isMaster: isMaster)
    }
}

/// A card's variant plus which printing of it (nil `detail` = the plain one).
struct CardPrinting: Hashable, Identifiable {
    let variant: CardVariant
    let detail: String?
    /// Part of a master set. Stamped, cosmos, jumbo and similar printings are not.
    let isMaster: Bool

    var id: String { "\(variant.rawValue)|\(detail ?? "")" }

    /// "Shadowless", "Cosmos Holo · Set Stamp"... nil for the plain printing.
    var detailLabel: String? { CardPrinting.label(forDetail: detail) }

    /// Full name, such as "Holo · Cosmos" or "Reverse Holo".
    var label: String {
        guard let detailLabel else { return variant.rawValue }
        return "\(variant.rawValue) · \(detailLabel)"
    }

    static func label(forDetail detail: String?) -> String? {
        guard let detail, !detail.isEmpty else { return nil }
        return detail.split(separator: "+").map { part in
            let key = String(part)
            if let known = knownLabels[key] { return known }
            return key.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }.joined(separator: " · ")
    }

    private static let knownLabels: [String: String] = [
        "shadowless": "Shadowless",
        "1999-2000-copyright": "1999-2000 ©",
        "set-logo": "Set Stamp",
        "staff": "Staff",
        "cosmos": "Cosmos",
        "jumbo": "Jumbo",
        "pokemon-center": "Pokémon Center",
        "pokemon-together": "Pokémon Together",
        "25th-celebration": "25th Celebration",
        "snowflake": "Holiday",
        "jun-hasebe": "Jun Hasebe",
        "eb-games": "EB Games",
        "gamestop": "GameStop",
        "game-stop": "GameStop",
        "play-pokemon": "Play! Pokémon",
        "pokemon-league": "Pokémon League",
        "prerelease": "Prerelease",
        "worlds": "Worlds",
        "world-championships": "Worlds",
        "trick-or-trade": "Trick or Trade",
        "galaxy": "Galaxy",
    ]
}


struct cardNumberProcessor {
    // MARK: - 1. Unified Card Number Extraction

    /// Extracts collector number and set total from anywhere in the scanned text.
    func readCardNumber(from fullText: String) -> (number: String?, denominator: String?) {
        var text = fullText
            .replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: "|", with: "/")
            .replacingOccurrences(of: "!", with: "/")
            .replacingOccurrences(of: "I", with: "/")
        
        // Standard fraction format: "081/198", "TG01/TG30", "25 / 102"
        let fractionRegex = /([A-Za-z]{0,3}\d{1,4})\s*\/\s*([A-Za-z]{0,3}\d{2,4})/
        if let match = text.firstMatch(of: fractionRegex) {
            let num = String(match.1).trimmingCharacters(in: .whitespaces)
            let denom = String(match.2).trimmingCharacters(in: .whitespaces)
            return (num, denom)
        }
        
        // Spaced format fallback (e.g. "081 198")
        let spacedRegex = /\b(\d{2,3})\s+(\d{3})\b/
        if let match = text.firstMatch(of: spacedRegex) {
            let num = String(match.1)
            let denom = String(match.2)
            return (num, denom)
        }
        
        // Promo format fallback (e.g. "SVP 025", "SWSH123")
        let promoRegex = /(?i)\b(SVP|SWSH|SM|XY)?\s*(\d{3,4})\b/
        if let match = text.firstMatch(of: promoRegex) {
            let prefix = match.1.map(String.init) ?? ""
            let number = String(match.2)
            return (prefix.isEmpty ? number : "\(prefix)\(number)", nil)
        }
        
        return (nil, nil)
    }

    // MARK: - 2. Text Cleaning & Token Scoring

    func cleanTextForMatching(_ rawText: String) -> String {
        let replaced = rawText.replacingOccurrences(of: "\n", with: " ")
        let allowedChars = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = String(replaced.unicodeScalars.filter { allowedChars.contains($0) })
        return filtered.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Checks if candidate card name tokens exist anywhere inside the OCR text block.
    func scoreCardNameInText(cardName: String, scannedText: String) -> Double {
        let cleanScanned = cleanTextForMatching(scannedText)
        let cleanTarget = cleanTextForMatching(cardName)
        
        guard !cleanScanned.isEmpty, !cleanTarget.isEmpty else { return 0.0 }
        
        // Exact substring match (e.g., "miraidon ex" appears verbatim in the text)
        if cleanScanned.contains(cleanTarget) {
            return 1.0
        }
        
        // Token-based matching for multi-word cards (e.g. "Professor's Research", "Pikachu ex")
        let targetTokens = cleanTarget.components(separatedBy: " ").filter { !$0.isEmpty }
        guard !targetTokens.isEmpty else { return 0.0 }
        
        let scannedTokens = Set(cleanScanned.components(separatedBy: " ").filter { !$0.isEmpty })
        let matchedCount = targetTokens.filter { scannedTokens.contains($0) }.count
        
        return Double(matchedCount) / Double(targetTokens.count)
    }

    // MARK: - 3. Unified Identification Pipeline

    func takeTextAndFindCard(fullText: String) async -> [PokemonCard] {
        print("\n--- [Card Identification Pipeline] ---")
        print("🔍 Full Unified OCR Text:\n\"\(fullText)\"")
        
        // 1. Extract numerator and denominator from full text
        let (rawNumOpt, rawDenomOpt) = readCardNumber(from: fullText)
        let rawNum = (rawNumOpt ?? "").trimmingCharacters(in: .whitespaces)
        let rawDenom = (rawDenomOpt ?? "").trimmingCharacters(in: .whitespaces)
        
        let cleanNum = rawNum.replacingOccurrences(of: "^0+", with: "", options: .regularExpression)
        let cleanDenom = rawDenom.replacingOccurrences(of: "^0+", with: "", options: .regularExpression)
        
        print("🔢 Extracted: Number = '\(rawNum)' (norm: '\(cleanNum)'), Denominator = '\(rawDenom)' (norm: '\(cleanDenom)')")
        
        // 2. Fetch Manifest
        guard let manifest = try? await PokemonAPIService.shared.fetchSetsManifest() else {
            print("❌ Pipeline Error: Could not load sets manifest.")
            return []
        }
        
        // 3. Find candidate sets matching denominator
        var candidateSets = manifest.filter {
            let printed = String($0.printedTotal)
            let total = String($0.total)
            return printed == rawDenom || total == rawDenom || printed == cleanDenom || total == cleanDenom
        }
        
        print("📦 Candidate Sets Matching Denominator (\(rawDenom)): [\(candidateSets.map { "\($0.id) (\($0.name))" }.joined(separator: ", "))]")
        
        // Fallback if no denominator matched: check modern sets
        if candidateSets.isEmpty {
            print("⚠️ No sets matched denominator '\(rawDenom)'. Searching recent sets.")
            // Newest ~25 sets (Scarlet & Violet onward, incl. Mega Evolution "me" sets)
            candidateSets = Array(manifest.sorted { $0.releaseDate > $1.releaseDate }.prefix(25))
        }
        
        var rankedCards: [(card: PokemonCard, score: Double)] = []
        
        // 4. Score cards across candidate sets
        for setItem in candidateSets {
            guard let cards = try? await PokemonAPIService.shared.fetchCards(for: setItem.id) else {
                continue
            }
            
            for card in cards {
                var score = 0.0
                let cardNormNum = card.number.replacingOccurrences(of: "^0+", with: "", options: .regularExpression)
                
                let numberMatches = (!rawNum.isEmpty && (card.number == rawNum || cardNormNum == cleanNum))
                let nameScore = scoreCardNameInText(cardName: card.name, scannedText: fullText)
                
                if numberMatches {
                    score += 0.6
                    print("   Found Number Match: [\(setItem.id)] #\(card.number) \(card.name) (Name Score: \(String(format: "%.2f", nameScore)))")
                }
                
                if nameScore > 0.4 {
                    score += (nameScore * 0.4)
                }
                
                if score > 0.5 {
                    rankedCards.append((card: card, score: score))
                }
            }
        }
        
        rankedCards.sort { $0.score > $1.score }
        
        if let best = rankedCards.first {
            print("✅ Best Match: \(best.card.name) [\(best.card.id)] (Score: \(String(format: "%.2f", best.score)))")
            
        } else {
            print("❌ No matching card found.")
        }
        print("--------------------------------------\n")
        
        return rankedCards.map { $0.card }
    }
}
