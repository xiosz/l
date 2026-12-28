// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 内容不动，露出来的高度从 0 长到全高，后面的内容跟着往下让
private struct Curtain: Layout, Animatable {
    var shown: Double
    var animatableData: Double { get { shown } set { shown = newValue } }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let s = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: s.width, height: max(s.height * shown, 0))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: b.origin, proposal: .init(width: b.width, height: nil))
    }
}

private struct CurtainModifier: ViewModifier {
    let shown: Double
    func body(content: Content) -> some View { Curtain(shown: shown) { content }.clipped().opacity(shown) }
}

extension AnyTransition {
    static var curtain: AnyTransition { .modifier(active: CurtainModifier(shown: 0), identity: CurtainModifier(shown: 1)) }
}

extension View {
    func curtain(_ shown: Double) -> some View { modifier(CurtainModifier(shown: shown)) }
}
