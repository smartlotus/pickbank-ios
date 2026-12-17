import SwiftUI
import PickBankCore
#if os(iOS)
import CoreMotion

@MainActor
final class CardTilt: ObservableObject {
    private let manager = CMMotionManager()
    static let available = CMMotionManager().isDeviceMotionAvailable
    @Published var tilt = CGSize.zero
    private var origin: CGSize?

    func update(_ enabled: Bool) {
        guard enabled else {
            manager.stopDeviceMotionUpdates()
            origin = nil
            tilt = .zero
            return
        }
        guard Self.available else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let gravity = motion?.gravity else { return }
            let point = CGSize(width: gravity.x, height: gravity.z)
            if let origin = self.origin {
                self.tilt = CGSize(width: max(-1, min(1, 3 * (point.width - origin.width))),
                                   height: max(-1, min(1, 3 * (point.height - origin.height))))
            } else { self.origin = point }
        }
    }
}
#endif

/// Front and reverse share one pivot. Swap visible surfaces only when edge-on.
private struct Flip: ViewModifier, Animatable {
    nonisolated var degrees: Double
    let item: CardexCard
    let radius: CGFloat
    nonisolated var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }
    func body(content: Content) -> some View {
        Group {
            if degrees > 90 {
                CardexArtworkView(card: item, cornerRadius: radius, back: true)
                    .scaleEffect(x: -1, y: 1)
            } else { content }
        }
        .rotation3DEffect(.degrees(degrees), axis: (0, 1, 0), perspective: 0.5)
    }
}

struct CardFace: View {
    let item: CardexCard
    let radius: CGFloat
    let back: Bool
    let useMotion: Bool
    #if os(iOS)
    @StateObject private var motion = CardTilt()
    @Environment(\.scenePhase) private var phase
    #endif

    var body: some View {
        CardexArtworkView(card: item, cornerRadius: radius)
            .modifier(Flip(degrees: back ? 180 : 0, item: item, radius: radius))
            #if os(iOS)
            .overlay {
                if useMotion {
                    let x = 0.5 + motion.tilt.width * 0.5
                    LinearGradient(colors: [.clear, .white.opacity(0.23), .clear],
                                   startPoint: UnitPoint(x: x - 0.4, y: 0), endPoint: UnitPoint(x: x + 0.4, y: 1))
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                }
            }
            .rotation3DEffect(.degrees(motion.tilt.width * 10), axis: (0, 1, 0))
            .rotation3DEffect(.degrees(motion.tilt.height * 8), axis: (1, 0, 0))
            .onChange(of: useMotion && phase == .active, initial: true) { old, new in
                if old || new { motion.update(new) }
            }
            .onDisappear { if useMotion { motion.update(false) } }
            #endif
    }
}
