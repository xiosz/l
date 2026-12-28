// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 有侧栏的时候，按钮都是系统工具栏里的，放哪儿由系统定：侧栏在左在右又跟着转屏、折叠变。
/// 这里只管接按在「工具」上的手指，工具条从那里放下来；侧栏盖在画面上面，画面里的手势收不到，所以识别器挂在窗口上。
/// 没有侧栏时按钮在右下角（见 CornerButtons），手指也在这里接：挂在窗口上的最先收到，不用等翻页、返回那些手势。
/// 垫在页面底下，铺满整屏
struct BarPress: UIViewControllerRepresentable {
    let press: ToolPress
    func makeUIViewController(context: Context) -> Controller { Controller(press) }
    func updateUIViewController(_ vc: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private let press: ToolPress
        private var from = CGPoint.zero
        private lazy var recognizer: UILongPressGestureRecognizer = {
            let g = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
            g.minimumPressDuration = 0
            g.delaysTouchesBegan = true
            g.delegate = self
            return g
        }()

        init(_ press: ToolPress) {
            self.press = press
            super.init(nibName: nil, bundle: nil)
            press.locate = { [weak self] in self?.toolsFrame }
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            // 导航栏会吃掉那一条上的点击，画面铺满整屏时要落到画面自己手里
            navigationController?.navigationBar.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            view.window?.addGestureRecognizer(recognizer)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard let safe = view.window?.safeAreaInsets else { return }
            // Duo 上和系统的按钮齐平，都在 48 这条线上；直板机要让到灵动岛下面
            let y = max(safe.left, safe.right) > 40 ? 48 : max(safe.top + 30, 48)
            if y != press.barY { DispatchQueue.main.async { self.press.barY = y } }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            recognizer.view?.removeGestureRecognizer(recognizer)
            navigationController?.navigationBar.isUserInteractionEnabled = true
        }

        private var page: UIViewController {
            var page: UIViewController = self
            while let p = page.parent, !(p is UINavigationController) { page = p }
            return page
        }
        private var toolsFrame: CGRect? { page.navigationItem.trailingItemGroups.last?.barButtonItems.last?.frame(in: view) }

        @objc private func pressed(_ g: UIGestureRecognizer) {
            let at = g.location(in: view)
            if g.state == .began { from = at }
            press.changed(g.state, CGSize(width: at.x - from.x, height: at.y - from.y))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // 面板、菜单盖在上面的时候不算，它们都不在根页面里
            guard let hit = touch.view, let root = view.window?.rootViewController?.view, hit.isDescendant(of: root) else { return false }
            if let corner = press.corner {
                guard corner.contains(touch.location(in: view)) else { return false }
                press.center = CGPoint(x: corner.midX, y: corner.midY)
                return true
            }
            // 侧栏里的按钮能直接按到，它们都不在这一页里面
            guard hit is UIControl, !hit.isDescendant(of: page.view) else { return false }
            let frame = hit.convert(hit.bounds, to: view)
            press.touched = CGPoint(x: frame.midX, y: frame.midY)
            // 不是工具的，系统自己会处理
            guard ["工具", "收起工具"].contains(hit.accessibilityLabel ?? "") || toolsFrame?.contains(touch.location(in: view)) == true else { return false }
            press.center = CGPoint(x: frame.midX, y: frame.midY)
            return true
        }

        /// 工具栏按钮自己也有手势，要让这一个先来
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }
    }
}
