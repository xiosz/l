// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 工具条上的一格
struct ToolItem: Identifiable {
    enum Action {
        case run(() -> Void)
        /// 每次弹出时现取，勾选的总是最新的
        case menu(() -> [UIMenuElement])
    }
    let title: String
    let symbol: String
    /// 有字就写字，不画图标
    var text: String?
    /// 角上点一颗小红点
    var hasNews = false
    let action: Action
    var id: String { title }
}

/// 按在工具按钮上的手指。按钮在系统工具栏里，由 BarPress 接了触摸，从这里告诉工具条
@MainActor
@Observable
final class ToolPress {
    /// 按钮的中心，从屏幕左上角算起。每次按下去现取
    var center = CGPoint.zero
    /// 按住了，或者已经滑开了：松手就选中指着的那格
    fileprivate var isHolding = false
    /// 右下角那颗在哪。空着就是按钮在侧栏里，或者现在不让按
    @ObservationIgnored var corner: CGRect?
    /// 写在画面顶上的字放在这条线上
    var barY: CGFloat = 48
    fileprivate var moved = CGSize.zero
    fileprivate var taps = 0
    fileprivate var drops = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored var locate: () -> CGRect? = { nil }
    /// 上一次按到的工具栏按钮在哪。系统说不出按钮位置时用它
    @ObservationIgnored var touched: CGPoint?

    /// 旁白、键盘直接点了按钮，没有手指
    func tap() {
        if let f = locate(), !f.isEmpty { center = CGPoint(x: f.midX, y: f.midY) } else if let touched { center = touched }
        taps += 1
    }

    func changed(_ state: UIGestureRecognizer.State, _ moved: CGSize) {
        self.moved = moved
        switch state {
        case .began:
            timer = Task { try? await Task.sleep(for: .milliseconds(180)); if !Task.isCancelled { isHolding = true } }
            return
        case .changed:
            if hypot(moved.width, moved.height) > 12 { isHolding = true }
            return
        case .ended: if isHolding { drops += 1 } else { taps += 1 }
        default: isHolding = false
        }
        timer?.cancel()
    }
}

/// 从工具栏按钮底下垂下来的一条玻璃，图标竖着排。Duo 上正好落在侧栏里，不挡画面。
/// 点一下放下来，再点或点画面收起；按住往下滑到想要的那格松手也行。选完就收
struct ToolStrip: View {
    let items: [ToolItem]
    let press: ToolPress
    var namesOnRight = false
    var room: CGFloat = .infinity
    /// 按钮在右下角时往上展开
    var opensUp = false
    @Binding var isOpen: Bool
    var onShow: (Bool) -> Void = { _ in }
    @State private var menu: String?
    @State private var idle: Task<Void, Never>?
    /// 自定义顺序（长按拖动排序，持久化）
    @State private var order: [String] = UserDefaults.standard.stringArray(forKey: "tool.order") ?? []
    @State private var dragging: String?
    @State private var dragOffset = CGSize.zero
    private var sorted: [ToolItem] {
        items.sorted { a, b in
            let ia = order.firstIndex(of: a.title) ?? Int.max, ib = order.firstIndex(of: b.title) ?? Int.max
            return ia == ib ? (items.firstIndex { $0.title == a.title } ?? 0) < (items.firstIndex { $0.title == b.title } ?? 0) : ia < ib
        }
    }

    /// 气泡弹窗：3 列九宫格，跟随系统液态玻璃
    private static let cols = 3
    private static let cellW: CGFloat = 68, cellH: CGFloat = 58, drop: CGFloat = 36
    private var rows: Int { Int(ceil(Double(max(items.count, 1)) / Double(Self.cols))) }
    private var width: CGFloat { CGFloat(Self.cols) * Self.cellW + 16 }
    private var height: CGFloat { CGFloat(rows) * Self.cellH + 16 }
    private var isShown: Bool { isOpen || press.isHolding }
    private var target: Int? { press.isHolding ? pointed(by: press.moved) : nil }

    var body: some View {
        ZStack {
            if isShown {
                bubble.transition(.scale(scale: 0.85, anchor: opensUp ? .bottomTrailing : .topTrailing).combined(with: .opacity))
            }
        }
        .frame(width: width, height: height)
        .offset(x: namesOnRight ? width / 2 - 28 : -(width / 2 - 28),
                y: (opensUp ? -1 : 1) * (Self.drop + height / 2))
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isShown)
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: target)
        .sensoryFeedback(.selection, trigger: target) { _, new in new != nil }
        .sensoryFeedback(.impact(weight: .light), trigger: isShown)
        .onChange(of: isShown) { _, on in onShow(on); if on { armIdle() } else { idle?.cancel() } }
        .onChange(of: press.taps) { isOpen.toggle() }
        .onChange(of: press.drops) {
            let picked = pointed(by: press.moved).map { items[$0] }
            if case .menu = picked?.action { isOpen = true; menu = picked?.id } else { isOpen = false }
            press.isHolding = false
            if case .run(let run) = picked?.action { run() }
        }
    }

    /// 打开后 3 秒无操作自动收缩；菜单开着时不收
    private func armIdle() {
        idle?.cancel()
        idle = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, menu == nil, !press.isHolding, dragging == nil { isOpen = false }
        }
    }

    private var bubble: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cellW), spacing: 0), count: Self.cols), spacing: 0) {
            ForEach(Array(sorted.enumerated()), id: \.element.id) { i, item in cell(item, isTarget: target == i) }
        }
        .padding(8)
        .frame(width: width, height: height)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
    }

    @ViewBuilder private func cell(_ item: ToolItem, isTarget: Bool) -> some View {
        // 点击才进功能；长按不进功能，长按后拖动才排序，带拖拽动画
        glyph(item, isTarget)
            .background {
                if case .menu(let make) = item.action {
                    MenuButton(name: item.title, make: make, opens: Binding(get: { menu == item.id }, set: { if !$0 { menu = nil } })) { isOpen = false }
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(dragging == item.title ? 1.18 : 1)
            .shadow(color: .black.opacity(dragging == item.title ? 0.45 : 0), radius: dragging == item.title ? 10 : 0, y: 4)
            .opacity(dragging == nil || dragging == item.title ? 1 : 0.55)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: dragging)
            .allowsHitTesting(isOpen)
            .offset(dragging == item.title ? dragOffset : .zero)
            .zIndex(dragging == item.title ? 1 : 0)
            .onTapGesture {
                guard isOpen, dragging == nil else { return }
                switch item.action {
                case .run(let run): isOpen = false; run()
                case .menu: menu = item.id
                }
            }
            .gesture(LongPressGesture(minimumDuration: 0.35).sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { v in
                    guard isOpen, case .second(true, let drag) = v else { return }
                    if dragging != item.title { dragging = item.title }
                    dragOffset = drag?.translation ?? .zero
                    armIdle()
                }
                .onEnded { v in
                    defer { dragging = nil; dragOffset = .zero }
                    guard isOpen, case .second(true, let drag?) = v else { return }
                    var titles = sorted.map(\.title)
                    guard let from = titles.firstIndex(of: item.title) else { return }
                    let col = min(max((from % Self.cols) + Int((drag.translation.width / Self.cellW).rounded()), 0), Self.cols - 1)
                    let row = min(max((from / Self.cols) + Int((drag.translation.height / Self.cellH).rounded()), 0), rows - 1)
                    let to = min(row * Self.cols + col, titles.count - 1)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        titles.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
                        order = titles
                    }
                    UserDefaults.standard.set(titles, forKey: "tool.order")
                })
            .accessibilityLabel(item.title)
    }

    private func glyph(_ item: ToolItem, _ isTarget: Bool) -> some View {
        VStack(spacing: 3) {
            if let text = item.text { Text(text).font(.system(size: 13, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(height: 22) }
            else { Image(systemName: item.symbol).font(.system(size: 19, weight: .medium)).frame(height: 22) }
            Text(item.title).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .overlay(alignment: .topTrailing) { if item.hasNews { NewsDot().offset(x: 14, y: -2) } }
        .foregroundStyle(isTarget ? .black : .white)
        .frame(width: Self.cellW, height: Self.cellH)
        .background { if isTarget { RoundedRectangle(cornerRadius: 14).fill(.white).padding(3) } }
        .contentShape(.rect)
    }

    /// 按住滑动选格：按九宫格位置算
    private func pointed(by t: CGSize) -> Int? {
        let y = opensUp ? height + t.height + Self.drop : t.height - Self.drop
        guard y > -8, y < height + 8 else { return nil }
        let row = min(max(Int(y / Self.cellH), 0), rows - 1)
        // 气泡靠右展开时，按钮在气泡右下/右上角
        let x = namesOnRight ? t.width + 28 : width - 28 + t.width
        let col = min(max(Int(x / Self.cellW), 0), Self.cols - 1)
        let i = row * Self.cols + col
        return items.indices.contains(i) ? i : nil
    }
}

/// 从按钮那头展开
private struct Unroll: ViewModifier, Animatable {
    var amount: CGFloat
    let isUp: Bool
    var animatableData: CGFloat { get { amount } set { amount = newValue } }
    func body(content: Content) -> some View {
        content.mask(alignment: isUp ? .bottom : .top) { Capsule().scaleEffect(y: max(amount, 0.01), anchor: isUp ? .bottom : .top) }
            .opacity(min(amount * 2, 1)).offset(y: (amount - 1) * (isUp ? -14 : 14))
    }
}

/// 系统工具栏里的按钮只认一张图，红点要画进图里
enum ToolIcon {
    @MainActor static let withNews: UIImage = {
        let symbol = UIImage(systemName: "slider.horizontal.3", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .large))!.withTintColor(.white, renderingMode: .alwaysOriginal)
        let gap: CGFloat = 3, d = NewsDot.size, box = CGSize(width: symbol.size.width + gap * 2, height: symbol.size.height + gap * 2)
        return UIGraphicsImageRenderer(size: box).image { c in
            symbol.draw(at: CGPoint(x: gap, y: gap))
            UIColor(Color.brand).setFill()
            c.cgContext.fillEllipse(in: CGRect(x: box.width - d, y: 0, width: d, height: d))
        }.withRenderingMode(.alwaysOriginal)
    }()
}

/// 盖在图标上的透明按钮，点了弹系统菜单。SwiftUI 的 Menu 不能从代码里弹开，按住松手的时候用不了
private struct MenuButton: UIViewRepresentable {
    let name: String
    let make: () -> [UIMenuElement]
    @Binding var opens: Bool
    /// 选了，或者没选就关了
    let closed: () -> Void

    final class Button: UIButton {
        var closed: () -> Void = {}
        override func contextMenuInteraction(_ i: UIContextMenuInteraction, willEndFor c: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
            super.contextMenuInteraction(i, willEndFor: c, animator: animator)
            closed()
        }
    }
    final class Coordinator { var make: () -> [UIMenuElement] = { [] } }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Button {
        let b = Button(type: .custom), c = context.coordinator
        b.showsMenuAsPrimaryAction = true
        b.overrideUserInterfaceStyle = .dark
        b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { $0(c.make()) }])
        return b
    }

    func updateUIView(_ b: Button, context: Context) {
        context.coordinator.make = make
        b.closed = closed
        b.accessibilityLabel = name
        guard opens else { return }
        DispatchQueue.main.async {
            opens = false
            // 不在窗口里时弹菜单，系统会直接崩
            if b.window != nil { b.performPrimaryAction() }
        }
    }
}
