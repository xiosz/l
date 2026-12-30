// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 轮盘上的一颗
struct WheelPetal {
    let icon: String
    let title: String
    /// 清晰度那颗底下显当前档位，其余为 nil
    var value: String? = nil
    let run: () -> Void
}

/// 长按画面中间冒出来的轮盘。四颗绕着手指，往一个方向滑高亮那颗，松手执行。只有一层，不展开子级。
enum VideoWheel {
    /// 四颗离圆心多远
    static let radius: CGFloat = 92
    /// 圆心附近这块是「取消区」，松手不选
    static let dead: CGFloat = 34
    /// 上、右、下、左
    static let offsets: [CGSize] = [
        CGSize(width: 0, height: -radius),
        CGSize(width: radius, height: 0),
        CGSize(width: 0, height: radius),
        CGSize(width: -radius, height: 0),
    ]

    /// 手指现在离哪颗最近；在取消区里是 nil
    static func pick(center: CGPoint, finger: CGPoint) -> Int? {
        let r = hypot(finger.x - center.x, finger.y - center.y)
        guard r > dead else { return nil }
        func dist(_ o: CGSize) -> CGFloat { hypot(finger.x - center.x - o.width, finger.y - center.y - o.height) }
        return offsets.indices.min { dist(offsets[$0]) < dist(offsets[$1]) }
    }
}

/// 轮盘的样子
struct RadialWheel: View {
    let center: CGPoint
    let petals: [WheelPetal]
    let selected: Int?

    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(0.25)).frame(width: 10, height: 10).position(center)
            ForEach(petals.indices, id: \.self) { i in
                bubble(petals[i], picked: selected == i)
                    .position(x: center.x + VideoWheel.offsets[i].width, y: center.y + VideoWheel.offsets[i].height)
            }
        }
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(scale: 0.86)))
    }

    private func bubble(_ p: WheelPetal, picked: Bool) -> some View {
        VStack(spacing: 5) {
            if let v = p.value {
                Text(v).font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            }
            Image(systemName: p.icon).font(.system(size: 22, weight: .medium))
                .frame(width: 58, height: 58)
                .foregroundStyle(picked ? Color.black : .white)
                .background(picked ? AnyShapeStyle(.white) : AnyShapeStyle(.clear), in: .circle)
                .glassEffect(.regular, in: .circle)
            Text(p.title).font(.caption2.weight(.medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 2)
        }
        .scaleEffect(picked ? 1.14 : 1)
        .animation(.snappy(duration: 0.16), value: picked)
    }
}

/// 松手落在清晰度上之后弹出的档位：一排玻璃胶囊，点一个选中，点别处收起
struct QualityPicker: View {
    let width: CGFloat
    let y: CGFloat
    let levels: [Quality]
    let current: Quality
    let pick: (Quality) -> Void
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.clear.contentShape(.rect).onTapGesture(perform: dismiss)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(levels, id: \.self) { q in
                        let on = q == current
                        Button { pick(q) } label: {
                            Text(q.title).font(.footnote.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(on ? Color.black : .white)
                                .padding(.horizontal, 15).frame(height: 42)
                                .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.clear), in: .capsule)
                                .glassEffect(.regular, in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .position(x: width / 2, y: y)
        }
        .transition(.opacity)
    }
}
