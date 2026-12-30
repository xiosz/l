// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 系统没有侧栏的时候（Duo 展开竖着拿、直板机），两颗按钮合成一条放右下角，拇指够得着。
/// 上面是工具，往上展开；下面是私信，从别处点进来的是返回
struct CornerButtons: View {
    let press: ToolPress
    let isOpen: Bool
    let title: String
    let symbol: String
    var badge = 0
    /// 评论盖着、正在写弹幕的时候藏起来，也不收手指
    var isShown = true
    let action: () -> Void

    @State private var frame = CGRect.zero

    static let size = CGSize(width: 50, height: 104)
    /// 主页面私信进了工具条，角上只剩工具一颗
    var single = false
    var height: CGFloat { single ? Self.size.height / 2 : Self.size.height }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: isOpen ? "xmark" : "slider.horizontal.3")
                .contentTransition(.symbolEffect(.replace))
                .overlay(alignment: .topTrailing) { if !isOpen, Updater.shared.hasNews { NewsDot().offset(x: 3, y: -4) } }
                .frame(width: Self.size.width, height: Self.size.height / 2).contentShape(.rect)
                // 手指由 BarPress 接，和侧栏里那颗一样：点一下展开，按住往上滑松手选中
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("watch")) } action: { frame = $0; register() }
                // 从别的页面回来时位置没变，上面那句不会再来，要自己重新登记
                .onAppear(perform: register)
                .onDisappear { press.corner = nil }
                .onChange(of: isShown) { register() }
                .accessibilityElement().accessibilityAddTraits(.isButton)
                .accessibilityLabel(isOpen ? "收起工具" : "工具").accessibilityAction { press.tap() }
            if !single { Button(action: action) {
                Image(systemName: symbol)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(badge > 99 ? "99+" : "\(badge)").font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16).background(Color.brand, in: .capsule).fixedSize().offset(x: 13, y: -11)
                        }
                    }
                    .frame(width: Self.size.width, height: Self.size.height / 2).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            }
        }
        .font(.system(size: 18, weight: .medium)).foregroundStyle(.white)
        .animation(.smooth(duration: 0.2), value: isOpen)
        .glassEffect(.clear.interactive(), in: .capsule)
        .opacity(isShown ? 1 : 0)
        .animation(.smooth(duration: 0.2), value: isShown)
    }

    private func register() {
        guard !frame.isEmpty else { return }
        press.corner = isShown ? frame : nil
        press.center = CGPoint(x: frame.midX, y: frame.midY)
    }
}
