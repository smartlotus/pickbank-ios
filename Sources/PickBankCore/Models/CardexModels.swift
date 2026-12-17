import Foundation

/// A catalog design contains display metadata only. The ledger stores its ID.
public struct CardexCard: Identifiable, Decodable, Sendable, Hashable {
    public let id: String
    public let issuerId: String
    public let issuerName: String
    public let issuerEnglish: String
    public let name: String
    public let englishName: String
    public let networks: [String]
    public let kind: String
    public let region: String
    public let material: String
    public let colors: [String]
    public let aliases: [String]?
    public let year: Int?
    public let orientation: String
    public let design: String
    public let art: String?
    public let exact: Bool
    public let plate: String
    public let reverse: String

    public var displayTitle: String { name.isEmpty ? englishName : name }
    public var isPortrait: Bool { orientation == "portrait" }
    public func title(_ language: AppLanguage) -> String {
        language == .en && !englishName.isEmpty ? englishName : displayTitle
    }
    public func issuer(_ language: AppLanguage) -> String {
        language == .en && !issuerEnglish.isEmpty ? issuerEnglish : issuerName
    }
    public func finish(_ language: AppLanguage) -> String {
        let names = ["metal": ("金属", "Metal"), "metal-hybrid": ("复合金属", "Hybrid metal"),
                     "recycled": ("再生材料", "Recycled"), "transparent": ("透明", "Clear"),
                     "virtual": ("虚拟卡", "Virtual"), "plastic": ("塑料", "Plastic")]
        guard let label = names[material] else { return material }
        return language == .zhHans ? label.0 : label.1
    }
    public func artworkLabel(_ language: AppLanguage) -> String {
        if art == nil { return language == .zhHans ? "设计演绎" : "Illustration" }
        if exact { return language == .zhHans ? "产品卡面" : "Product artwork" }
        return language == .zhHans ? "同品牌参考图" : "Issuer reference"
    }
}

public struct CardexExhibit: Decodable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let englishName: String
    public let cardIds: [String]
}

public struct CardexNetworkLabel: Decodable, Sendable {
    public let en: String
    public let zh: String
}

public enum CardexScope: Hashable, Sendable {
    case all, favorites, bound, metal, portrait, virtual, illustrated, exhibit(String)
}

public struct CardexQuery: Hashable, Sendable {
    public var scope: CardexScope
    public var search: String
    public var region: String?
    public var favoriteIDs: [String]
    public var walletIDs: [String]

    public init(scope: CardexScope = .all, search: String = "", region: String? = nil,
                favoriteIDs: [String] = [], walletIDs: [String] = []) {
        self.scope = scope
        self.search = search
        self.region = region
        self.favoriteIDs = favoriteIDs
        self.walletIDs = walletIDs
    }
}

/// Immutable after loading. Filtering returns offsets, never copies the full designs.
public final class CardexCatalog: Sendable {
    private struct Payload: Decodable {
        let schemaVersion: Int
        let cards: [CardexCard]
        let networks: [String: CardexNetworkLabel]
        let exhibits: [CardexExhibit]
    }

    public let cards: [CardexCard]
    public let networks: [String: CardexNetworkLabel]
    public let exhibits: [CardexExhibit]
    public let regions: [String]
    private let locations: [String: Int]
    private let searchIndex: [String]
    private let order: [Int]

    public init(data: Data) throws {
        let source = try JSONDecoder().decode(Payload.self, from: data)
        guard source.schemaVersion == 2, !source.cards.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let featured = ["amex-us.platinum.2024", "chase.sapphire-reserve.2024", "monzo.monzo-card.coral",
                        "amex-us.gold.2024", "cmb.classic-platinum.2023", "hsbc-hk.premier.2024"]
        var positions = [String: Int]()
        var index = [String]()
        index.reserveCapacity(source.cards.count)
        var exact = [Int](), other = [Int]()
        for (offset, card) in source.cards.enumerated() {
            guard !card.id.isEmpty, positions.updateValue(offset, forKey: card.id) == nil,
                  card.networks.allSatisfy({ source.networks[$0] != nil }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let labels = card.networks.compactMap { source.networks[$0] }.map { "\($0.en) \($0.zh)" }
            let metadata = [card.id, card.name, card.englishName, card.issuerName, card.issuerEnglish,
                            card.region, card.material, card.finish(.zhHans), card.kind, card.design]
            index.append((metadata + (card.aliases ?? []) + labels).joined(separator: " ").lowercased())
            if !featured.contains(card.id) {
                if card.exact { exact.append(offset) } else { other.append(offset) }
            }
        }
        guard source.exhibits.allSatisfy({ $0.cardIds.allSatisfy { positions[$0] != nil } }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        cards = source.cards
        locations = positions
        networks = source.networks
        exhibits = source.exhibits
        regions = Array(Set(source.cards.map(\.region))).sorted()
        searchIndex = index
        order = featured.compactMap { positions[$0] } + exact + other
    }

    public func card(_ id: String?) -> CardexCard? {
        id.flatMap { locations[$0] }.map { cards[$0] }
    }

    public func matches(_ query: CardexQuery) -> [Int] {
        let offsets: [Int]
        switch query.scope {
        case .all: offsets = order
        case .metal: offsets = order.filter { cards[$0].material.hasPrefix("metal") }
        case .virtual: offsets = order.filter { cards[$0].material == "virtual" }
        case .portrait: offsets = order.filter { cards[$0].isPortrait }
        case .illustrated: offsets = order.filter { cards[$0].art == nil }
        case .favorites: offsets = query.favoriteIDs.compactMap { locations[$0] }
        case .bound: offsets = query.walletIDs.compactMap { locations[$0] }
        case .exhibit(let id):
            offsets = exhibits.first(where: { $0.id == id })?.cardIds.compactMap { locations[$0] } ?? []
        }
        let terms = query.search.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty && query.region == nil { return offsets }
        return offsets.filter { i in
            (query.region == nil || cards[i].region == query.region) && terms.allSatisfy { searchIndex[i].contains($0) }
        }
    }

    public func position(of id: String?, in results: [Int], fallback: Int = 0) -> Int {
        if let id, let offset = locations[id], let match = results.firstIndex(of: offset) { return match }
        return min(max(0, results.count - 1), max(0, fallback))
    }
}

public enum CardexPaging {
    /// One slow stroke selects one design. Momentum can advance up to three.
    public static func destination(index: Int, count: Int, translation: Double, predicted: Double) -> Int {
        guard count > 0 else { return 0 }
        let displacement = translation * 0.65 + predicted * 0.35
        let hops = abs(displacement) < 38 ? 0 : min(3, 1 + Int(max(0, abs(displacement) - 78) / 116))
        return min(count - 1, max(0, index + (displacement < 0 ? hops : -hops)))
    }

    public static func window(index: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let bounded = min(count - 1, max(0, index))
        return max(0, bounded - 1)..<min(count, bounded + 5)
    }
}
