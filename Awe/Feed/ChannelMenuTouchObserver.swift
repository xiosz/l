// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

/// 长按确认时给一次触感。提前滑动则交回原来的下拉手势。
struct ChannelSelectionGesture: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let update: (UIGestureRecognizer.State, CGPoint) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let impact = UIImpactFeedbackGenerator(style: .medium)

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            impact.prepare()
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }

        // 轻点后紧接着长按时，双击判定期间也要收到第二次落指。
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.32
        hold.allowableMovement = 8
        hold.delegate = context.coordinator
        return hold
    }

    func updateUIGestureRecognizer(_ hold: UILongPressGestureRecognizer, context: Context) {
        hold.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        if hold.state == .began { context.coordinator.impact.impactOccurred() }
        update(hold.state, context.converter.localLocation)
    }
}

/// 只在频道菜单展开时挂到窗口。落指时判断位置，点击和滑动仍交给原来的控件。
struct ChannelMenuTouchObserver: UIViewRepresentable {
    let onDismiss: () -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.onDismiss = onDismiss }

    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.detach() }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var onDismiss: (() -> Void)?
        private let observer = UITapGestureRecognizer()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            observer.delegate = self
            window?.addGestureRecognizer(observer)
        }

        func detach() { observer.view?.removeGestureRecognizer(observer) }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if !bounds.insetBy(dx: -2, dy: -2).contains(touch.location(in: self)) { onDismiss?() }
            return false
        }
    }
}
