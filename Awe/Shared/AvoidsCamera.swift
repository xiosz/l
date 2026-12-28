// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension View {
    /// 贴着屏幕底边的条：摄像头正好压在左右两头时往里收，按钮不会被挡住
    func avoidsCamera() -> some View { modifier(AvoidsCamera()) }
}

private struct AvoidsCamera: ViewModifier {
    struct Gap: Equatable { var left: CGFloat = 0, right: CGFloat = 0 }
    @State private var gap = Gap()

    func body(content: Content) -> some View {
        content
            .padding(.leading, gap.left).padding(.trailing, gap.right)
            // 量的是外框，收进去以后它不变，不会来回跳
            .onGeometryChange(for: Gap.self, of: Self.measure) { gap = $0 }
    }

    nonisolated private static func measure(_ geo: GeometryProxy) -> Gap {
        guard #available(iOS 27.1, *) else { return Gap() }
        let box = CGRect(origin: .zero, size: geo.size)
        var gap = Gap()
        for r in geo.reservedRegions(kind: .occlusion) where r.isActive {
            let f = r.frame
            guard f.width > 0, f.insetBy(dx: -4, dy: -4).intersects(box) else { continue }
            if f.midX > box.midX { gap.right = max(gap.right, box.maxX - f.minX + 8) } else { gap.left = max(gap.left, f.maxX - box.minX + 8) }
        }
        return gap
    }
}
