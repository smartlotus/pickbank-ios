import Foundation
import PickBankCore
import SwiftUI
import ImageIO

public enum CardexCatalogStore {
    public static var hasFullLibrary: Bool { resource("catalog.json") != nil }

    public static func loadCatalog() -> CardexCatalog? {
        guard let url = resource("catalog.json") ?? resource("sample.json"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? CardexCatalog(data: data)
    }

    public static func resource(_ path: String) -> URL? {
        guard !path.isEmpty, !path.contains(".."), !path.hasPrefix("/") else { return nil }
        return Bundle.module.url(forResource: "Cardex/" + path, withExtension: nil)
    }
}

@MainActor
private enum CardImages {
    static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    static func image(_ path: String) -> CGImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        guard let url = CardexCatalogStore.resource(path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache.setObject(image, forKey: path as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}

public struct CardexArtworkView: View {
    public let card: CardexCard
    public let cornerRadius: CGFloat
    public let back: Bool

    public init(card: CardexCard, cornerRadius: CGFloat = 24, back: Bool = false) {
        self.card = card
        self.cornerRadius = cornerRadius
        self.back = back
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                if !back, let art = card.art, let image = CardImages.image(art) {
                    // Preserve the full product even when the reference orientation differs.
                    Color.black
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    generatedFace(size)
                }
                LinearGradient(colors: [.white.opacity(0.1), .clear, .black.opacity(0.1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }.frame(width: size.width, height: size.height)
        }
        .clipShape(shape).overlay(shape.stroke(.white.opacity(0.24), lineWidth: 0.7))
        .contentShape(shape)
        .accessibilityHidden(true)
    }

    private func generatedFace(_ size: CGSize) -> some View {
        let colors = card.colors.compactMap { UInt32($0.drop(while: { $0 == "#" }), radix: 16).map { Color(hex: $0) } }
        let unit = max(size.width, size.height) / 340
        return ZStack {
            LinearGradient(colors: colors.isEmpty ? [.gray, .black] : colors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let plate = CardImages.image(back ? card.reverse : card.plate) {
                Image(decorative: plate, scale: 1).resizable().scaledToFill()
                    .frame(width: size.width, height: size.height).opacity(back ? 0.85 : 0.44)
            } else {
                ForEach(0..<9, id: \.self) { offset in
                    Circle().stroke(.white.opacity(0.2), lineWidth: unit)
                        .padding(CGFloat(offset) * 6 * unit).offset(x: size.width * 0.33, y: -size.height * 0.28)
                }
            }
            if back {
                VStack {
                    Color.black.opacity(0.8).frame(height: 42 * unit).padding(.top, 20 * unit)
                    Spacer()
                    Text("CARDEX   /   \(card.region)").font(.system(size: 11 * unit, design: .monospaced)).padding(14 * unit)
                }
            } else {
                VStack(alignment: .leading) {
                    Text(card.issuerEnglish.uppercased()).font(.system(size: 12 * unit, weight: .semibold)).tracking(unit)
                    Spacer()
                    RoundedRectangle(cornerRadius: 5 * unit).fill(.white.opacity(0.5))
                        .frame(width: 35 * unit, height: 26 * unit)
                    Spacer()
                    Text(card.englishName).font(.system(size: 20 * unit, weight: .medium, design: .serif))
                    HStack {
                        Text(card.region)
                        Spacer()
                        Text(card.networks.first?.uppercased() ?? "STUDIO")
                    }.font(.system(size: 11 * unit, weight: .bold, design: .monospaced))
                }.lineLimit(1).minimumScaleFactor(0.55).padding(19 * unit)
            }
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.28), radius: unit)
        .frame(width: size.width, height: size.height)
    }
}
