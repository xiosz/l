// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

/// 狂戳点赞：连点两下算赞，不停手接着戳，每一下都算，两根手指轮着戳也行。
/// 它只数点击，从不「识别成功」，所以不挡翻页和别的手势
final class PokeRecognizer: UIGestureRecognizer {
    /// 戳在哪，窗口坐标
    var onPoke: ((CGPoint) -> Void)?
    private var starts: [UITouch: (at: CGPoint, time: TimeInterval)] = [:]
    private var last: (at: CGPoint, time: TimeInterval)?
    private var isPoking = false
    /// 正戳着，单击的动作先别做
    var isBusy: Bool { isPoking && ProcessInfo.processInfo.systemUptime - (last?.time ?? 0) < 0.8 }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    /// 双击、翻页识别成功时，系统会让同一处的其他识别器作废，它不能停
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches { starts[t] = (t.location(in: nil), t.timestamp) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches {
            guard let s = starts.removeValue(forKey: t) else { continue }
            let at = t.location(in: nil)
            guard hypot(at.x - s.at.x, at.y - s.at.y) < 16, t.timestamp - s.time < 0.35 else { continue }
            if let last {
                let gap = t.timestamp - last.time
                // 头两下要挨着点；戳起来以后戳哪儿都行
                isPoking = isPoking && gap < 0.6 || gap < 0.32 && hypot(at.x - last.at.x, at.y - last.at.y) < 60
            }
            last = (at, t.timestamp)
            if isPoking { onPoke?(at) }
        }
        if starts.isEmpty { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        touches.forEach { starts[$0] = nil }
        if starts.isEmpty { state = .failed }
    }

    override func reset() { starts = [:] }
}

struct PokeGesture: UIGestureRecognizerRepresentable {
    let space: NamedCoordinateSpace
    let action: (CGPoint) -> Void
    func makeUIGestureRecognizer(context: Context) -> PokeRecognizer { PokeRecognizer() }
    func updateUIGestureRecognizer(_ r: PokeRecognizer, context: Context) {
        let converter = context.converter
        r.onPoke = { action(converter.convert(globalPoint: $0, to: space)) }
    }
}

/// 冒出来的爱心，过一秒自己收走
@MainActor
@Observable
final class Hearts {
    struct Heart: Identifiable { let id = UUID(); let at: CGPoint; let tilt: Double; let size: CGFloat }
    private(set) var all: [Heart] = []
    /// 一直备着，戳多快都跟得上
    private static let motor = UIImpactFeedbackGenerator(style: .medium)

    static func buzz() { motor.impactOccurred(); motor.prepare() }

    func pop(at p: CGPoint, size: CGFloat = 88) {
        let h = Heart(at: p, tilt: .random(in: -22...22), size: size)
        all.append(h)
        Task {
            try? await Task.sleep(for: .seconds(1))
            all.removeAll { $0.id == h.id }
        }
    }
}

struct HeartLayer: View {
    let hearts: Hearts
    var body: some View { ForEach(hearts.all) { HeartBurst(heart: $0).position($0.at) }.allowsHitTesting(false) }
}

private struct HeartBurst: View {
    let heart: Hearts.Heart
    @State private var shown = false
    @State private var gone = false
    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: heart.size))
            .foregroundStyle(Color.brand)
            .rotationEffect(.degrees(heart.tilt))
            .scaleEffect(gone ? 1.35 : shown ? 1 : 0.4)
            .opacity(gone ? 0 : shown ? 1 : 0)
            .offset(y: gone ? -60 : 0)
            .onAppear {
                withAnimation(.bouncy(duration: 0.3, extraBounce: 0.2)) { shown = true }
                withAnimation(.easeIn(duration: 0.35).delay(0.45)) { gone = true }
            }
    }
}
