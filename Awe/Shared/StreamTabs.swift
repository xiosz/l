// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 四条流。首页和看视频的页面共用一个选择，在哪边切另一边都跟着
enum Stream: String, Codable, Hashable, CaseIterable {
    case live, nearby, following, recommended
    @MainActor var title: String {
        switch self {
        case .recommended: "推荐"
        case .following: "关注"
        case .nearby: Locator.shared.city?.name ?? "同城"
        case .live: "直播"
        }
    }
}

/// 频道从左到右怎么排、哪几个不要，设置里可以改
@MainActor
@Observable
final class StreamOrder {
    static let shared = StreamOrder()
    var all: [Stream] { didSet { UserDefaults.standard.set(all.map(\.rawValue), forKey: "streams.order") } }
    private(set) var hidden: Set<Stream> { didSet { UserDefaults.standard.set(hidden.map(\.rawValue), forKey: "streams.hidden") } }
    var shown: [Stream] { all.filter { !hidden.contains($0) } }
    /// 打开时先放哪个
    var first: Stream { shown.contains(.recommended) ? .recommended : shown.last ?? .recommended }

    private init() {
        let d = UserDefaults.standard, saved = (d.stringArray(forKey: "streams.order") ?? []).compactMap(Stream.init)
        // 以后多了频道，旧的排法里没有的补在后面
        all = saved + Stream.allCases.filter { !saved.contains($0) }
        hidden = Set((d.stringArray(forKey: "streams.hidden") ?? []).compactMap(Stream.init))
        if shown.isEmpty { hidden = [] }
    }

    func show(_ s: Stream, _ on: Bool) { if on { hidden.remove(s) } else if shown.count > 1 { hidden.insert(s) } }
}

/// 直播、深圳、关注、推荐：写成一行字，当前的亮着。已经在同城了，再点城市名就是换城市
struct StreamTabs: View {
    @Environment(Router.self) private var router
    @State private var picksCity = false

    var body: some View {
        HStack(spacing: 16) {
            ForEach(StreamOrder.shared.shown, id: \.self) { s in
                let isOn = router.stream == s
                TextTab(title: s.title, isOn: isOn, mark: s == .nearby && isOn && Locator.shared.city != nil ? "chevron.down" : nil) {
                    if s == .nearby, isOn { picksCity = true } else { withAnimation(.smooth(duration: 0.3)) { router.stream = s } }
                }
                .background { if s == .nearby { Color.clear.sheet(isPresented: $picksCity) { CityPicker() } } }
            }
        }
        .fixedSize()
        .animation(.smooth(duration: 0.2), value: router.stream)
        .sensoryFeedback(.selection, trigger: router.stream)
    }
}

/// 看视频时左右划换流，顶上浮出现在这一条的名字，停稳一秒就走。同城的名字点了是换城市
struct StreamFlash: View {
    let stream: Stream
    /// 正在横着划
    let isSwiping: Bool
    /// 常驻：一直显示当前频道的胶囊（视频页顶部用），不自动隐藏
    var persistent = false
    @State private var isShown = false
    @State private var picksCity = false

    var body: some View {
        ZStack {
            if isShown || isSwiping || persistent {
                Button { if stream == .nearby { picksCity = true } } label: {
                    VStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Text(stream.title).font(.system(size: 17, weight: .bold)).contentTransition(.opacity)
                            if stream == .nearby, Locator.shared.city != nil { Image(systemName: "chevron.down").font(.system(size: 11, weight: .heavy)) }
                        }
                        // 一共几条，现在在第几条
                        HStack(spacing: 4) {
                            ForEach(StreamOrder.shared.shown, id: \.self) { s in Capsule().fill(.white.opacity(s == stream ? 1 : 0.35)).frame(width: s == stream ? 12 : 4, height: 3) }
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 46)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.black.opacity(0.15)), in: .capsule)
                .transition(.blurReplace.combined(with: .offset(y: -8)))
            }
        }
        .animation(.smooth(duration: 0.28), value: isShown || isSwiping)
        .animation(.smooth(duration: 0.22), value: stream)
        .background(Color.clear.sheet(isPresented: $picksCity) { CityPicker().preferredColorScheme(.dark) })
        .sensoryFeedback(.selection, trigger: stream)
        .task(id: "\(stream)|\(isSwiping)|\(picksCity)|\(Locator.shared.city?.code ?? "")") {
            if persistent { return }
            guard started, !isSwiping else { started = true; isShown = isSwiping; return }
            isShown = true
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { isShown = false }
        }
    }

    /// 刚打开不闪，换了才闪
    @State private var started = false
}

private let channelRowHeight: CGFloat = 40
private let channelLine = CGSize(width: 15, height: 2.5)
private let channelGap: CGFloat = 3

/// 视频页顶部的频道胶囊。点按或下拉展开，长按滑选，横滑时临时显示相邻频道。
struct ChannelBar: View {
    @Environment(Router.self) private var router
    /// 纵向菜单是否展开
    @Binding var expanded: Bool
    /// 横划时显示当前及相邻频道
    let isSwiping: Bool

    @State private var pull: CGFloat = 0
    @GestureState private var dragging = false
    @State private var dragOrigin: CGFloat = 0
    @State private var selection: ChannelSelection?
    @State private var resting = ChannelMotion()
    @State private var transition: ChannelTransition?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var horizontalExpanded = false
    @State private var horizontalVisible = false
    @State private var hideTask: Task<Void, Never>?
    @State private var picksCity = false

    private var threshold: CGFloat { min(32, ChannelStrip.travel(streams.count) * 0.45) }

    // 展开期间只记录指尖位置。等玻璃和文字都回到静止帧后，才显示选区、允许松手选台。
    private var readyToSelect: Bool { expanded && transition == nil && resting.progress == 1 }
    private var visibleSlide: ChannelSlide? { readyToSelect ? selection?.slide : nil }

    /// 展开时当前频道固定在第一位，其余按设置里的顺序排列
    private var streams: [Stream] {
        let shown = StreamOrder.shared.shown
        guard shown.contains(router.stream) else { return shown }
        return [router.stream] + shown.filter { $0 != router.stream }
    }

    /// 展开时露出来的三个横向频道：当前尽量居中，到头就贴边
    private var window: [Stream] {
        let all = StreamOrder.shared.shown
        guard all.count > 3, let i = all.firstIndex(of: router.stream) else { return all }
        let start = min(max(i - 1, 0), all.count - 3)
        return Array(all[start ..< start + 3])
    }

    /// 按最长的频道名定宽，动画过程中不重复测量。
    private func width(for streams: [Stream]) -> CGFloat {
        let size = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: .bold)
        let maxText = streams.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 30
        let arrowExtra: CGFloat = router.stream == .nearby && Locator.shared.city != nil ? 13 : 0
        return ceil(maxText + arrowExtra) + 32
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if horizontalVisible {
                horizontalBar
                    .onAppear { horizontalExpanded = true }
            } else {
                let channels = streams
                let panelWidth = width(for: channels)
                let textHeight = UIFont.preferredFont(forTextStyle: .subheadline).lineHeight
                TimelineView(.animation(paused: transition == nil)) { _ in
                    ChannelStrip(motion: transition?.current ?? resting, pull: pull, holding: selection != nil,
                                 slide: visibleSlide, width: panelWidth,
                                 streams: channels, active: router.stream, interactive: expanded,
                                 textHeight: textHeight, onCurrent: tapCurrent, onSelect: choose)
                }
                // 玻璃从中轴向两侧撑开，保持标题中心和旁边控件的位置。
                .frame(width: panelWidth)
                .contentShape(.rect)
                .gesture(ChannelSelectionGesture(enabled: channels.count > 1) { state, point in
                    track(state, at: point, width: panelWidth, channels: channels)
                })
                .sensoryFeedback(.selection, trigger: visibleSlide?.stream) { previous, next in
                    previous != nil && next != nil
                }
            }
        }
        .contentShape(.rect)
        // 长按后整次触摸都用于滑选，指尖暂时离开选区也不能让反向拖动收起菜单。
        .highPriorityGesture(verticalDrag, isEnabled: selection == nil)
        .background { Color.clear.sheet(isPresented: $picksCity) { CityPicker().preferredColorScheme(.dark) } }
        .sensoryFeedback(.selection, trigger: router.stream)
        .task(id: expanded) {
            let target: CGFloat = expanded ? 1 : 0
            guard transition != nil || resting.progress != target else { return }
            let next = ChannelTransition(from: transition?.current ?? resting, open: expanded, reduced: reduceMotion)
            transition = next
            try? await Task.sleep(for: .seconds(next.timeline.duration))
            guard !Task.isCancelled else { return }
            resting = ChannelMotion(progress: target, reveal: target)
            transition = nil
        }
        .onChange(of: expanded) {
            releasePull()
            if !expanded { selection = nil }
        }
        .onChange(of: dragging) { _, active in
            guard !active else { return }
            dragOrigin = 0
            releasePull()
        }
        .onChange(of: isSwiping) { _, now in
            if now { showHorizontal() } else { hideHorizontalLater() }
        }
        .onDisappear {
            hideTask?.cancel()
            transition = nil
            resting = ChannelMotion()
            pull = 0
            dragOrigin = 0
            selection = nil
            horizontalExpanded = false
            horizontalVisible = false
        }
    }

    private var horizontalBar: some View {
        HStack(spacing: 16) {
            ForEach(horizontalExpanded ? window : [router.stream], id: \.self) { s in
                let on = router.stream == s
                Button {
                    if s == .nearby, on {
                        picksCity = true
                    } else if s != router.stream {
                        withAnimation(.smooth(duration: 0.3)) { router.stream = s }
                        showHorizontal()
                        hideHorizontalLater()
                    }
                } label: {
                    VStack(spacing: channelGap) {
                        ChannelTitle(stream: s, selected: on)
                            .foregroundStyle(on ? .white : .white.opacity(0.55))
                        Capsule().fill(.white).frame(width: channelLine.width, height: channelLine.height).opacity(on ? 1 : 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16).frame(height: channelRowHeight)
        .glassEffect(.regular.tint(.black.opacity(0.07)), in: .capsule)
        .animation(.smooth(duration: 0.3), value: horizontalExpanded)
        .animation(.smooth(duration: 0.28), value: router.stream)
    }

    private var verticalDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                guard !horizontalVisible, streams.count > 1 else { return }
                let dy = value.translation.height
                guard abs(dy) > abs(value.translation.width) else { return }
                // 跟随手指到阈值后自动完成。继续往外拉时记录最远点，反向能立即收回。
                dragOrigin = expanded ? max(dragOrigin, dy) : min(dragOrigin, dy)
                let delta = dy - dragOrigin
                if abs(delta) >= threshold {
                    dragOrigin = dy
                    expanded.toggle()
                    return
                }
                guard !reduceMotion else { return }
                // 阈值内只给少量阻尼反馈，松手或触发开合后平滑交给关键帧。
                withAnimation(.interactiveSpring(response: 0.13, dampingFraction: 1)) { pull = delta * 0.28 }
            }
            .onEnded { value in
                guard !horizontalVisible, streams.count > 1 else { return }
                let delta = value.translation.height - dragOrigin
                guard abs(delta) > abs(value.translation.width), abs(delta) >= 10 else { return }
                let projected = value.predictedEndTranslation.height - dragOrigin
                if projected >= threshold { expanded = true }
                if projected <= -threshold { expanded = false }
            }
    }

    private func releasePull() {
        withAnimation(.easeOut(duration: 0.16)) { pull = 0 }
    }

    /// 只预览手指下的频道，松手后才切流。原地长按松手可继续点选。
    private func track(_ state: UIGestureRecognizer.State, at point: CGPoint, width: CGFloat, channels: [Stream]) {
        let target = ChannelSlide(at: point, width: width, channels: channels)
        switch state {
        case .began:
            selection = ChannelSelection(slide: target, keepOpenOnRelease: !expanded && target?.stream == router.stream)
            expanded = true
        case .changed:
            if target?.stream != router.stream { selection?.keepOpenOnRelease = false }
            selection?.slide = target
        case .ended:
            guard let current = selection else { return }
            selection = nil
            guard readyToSelect else { return }
            guard let target else { expanded = false; return }
            if target.stream != router.stream || !current.keepOpenOnRelease { choose(target.stream) }
        case .cancelled:
            selection = nil
            expanded = false
        default: break
        }
    }

    private func showHorizontal() {
        hideTask?.cancel()
        if horizontalVisible { horizontalExpanded = true }
        else { horizontalVisible = true }
    }

    private func hideHorizontalLater() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, !isSwiping else { return }
            withAnimation(.smooth(duration: 0.3)) { horizontalExpanded = false } completion: {
                if !horizontalExpanded, !isSwiping { horizontalVisible = false }
            }
        }
    }

    private func tapCurrent() {
        if router.stream == .nearby, Locator.shared.city != nil {
            if expanded { expanded = false }
            picksCity = true
        } else if streams.count > 1 {
            expanded.toggle()
        }
    }

    private func choose(_ s: Stream) {
        if s != router.stream { withAnimation(.smooth(duration: 0.3)) { router.stream = s } }
        expanded = false
    }
}

/// 只在开合期间逐帧采样，反向操作从当下的形态接续。
private struct ChannelTransition {
    let timeline: KeyframeTimeline<ChannelMotion>
    private let start = CACurrentMediaTime()

    init(from motion: ChannelMotion, open: Bool, reduced: Bool) {
        timeline = KeyframeTimeline(initialValue: motion) {
            motion.transition(open: open, reduced: reduced)
        }
    }

    var current: ChannelMotion { timeline.value(time: CACurrentMediaTime() - start) }
}

/// 玻璃高度、横向撑开与文字显现分别计时。
private struct ChannelMotion {
    var progress: CGFloat = 0
    var stretch = CGSize.zero
    var reveal: CGFloat = 0

    @KeyframesBuilder<ChannelMotion>
    func transition(open: Bool, reduced: Bool) -> some Keyframes<ChannelMotion> {
        let target: CGFloat = open ? 1 : 0
        let remaining = target - progress
        KeyframeTrack(\.progress) {
            if reduced {
                LinearKeyframe(target, duration: 0.12)
            } else if open {
                CubicKeyframe(progress - 0.013 * remaining, duration: 0.044, endVelocity: 0)
                CubicKeyframe(progress + 0.46 * remaining, duration: 0.066)
                CubicKeyframe(progress + 0.89 * remaining, duration: 0.058)
                CubicKeyframe(1 + 0.027 * remaining, duration: 0.062, endVelocity: 0)
                CubicKeyframe(1 - 0.003 * remaining, duration: 0.085, endVelocity: 0)
                CubicKeyframe(1, duration: 0.065, endVelocity: 0)
            } else {
                CubicKeyframe(progress * 1.01, duration: 0.045, endVelocity: 0)
                CubicKeyframe(progress * 0.58, duration: 0.071)
                CubicKeyframe(progress * 0.072, duration: 0.069)
                CubicKeyframe(progress * -0.014, duration: 0.040, endVelocity: 0)
                CubicKeyframe(0, duration: 0.075, endVelocity: 0)
            }
        }
        KeyframeTrack(\.stretch) {
            if reduced {
                MoveKeyframe(.zero)
            } else {
                let peak = open ? CGSize(width: 9, height: -1.25) : CGSize(width: 5, height: 0.6)
                CubicKeyframe(peak, duration: open ? 0.100 : 0.105, endVelocity: .zero)
                CubicKeyframe(.zero, duration: open ? 0.220 : 0.152, endVelocity: .zero)
            }
        }
        KeyframeTrack(\.reveal) {
            if reduced {
                LinearKeyframe(target, duration: 0.12)
            } else {
                LinearKeyframe(reveal, duration: open ? 0.108 : 0.008)
                CubicKeyframe(target, duration: open ? 0.139 : 0.136, startVelocity: 0, endVelocity: 0)
            }
        }
    }
}

private struct ChannelTitle: View {
    let stream: Stream
    let selected: Bool

    var body: some View {
        HStack(spacing: channelGap) {
            Text(stream.title).font(.subheadline.weight(selected ? .bold : .medium)).fixedSize()
            if stream == .nearby, selected, Locator.shared.city != nil {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .heavy))
            }
        }
    }
}

private struct ChannelSelection {
    var slide: ChannelSlide?
    var keepOpenOnRelease: Bool
}

/// 按展开后的行高计算手指所在的频道和玻璃拉伸幅度。
private struct ChannelSlide {
    let stream: Stream
    let y: CGFloat
    let stretch: CGFloat

    init?(at point: CGPoint, width: CGFloat, channels: [Stream]) {
        let height = CGFloat(channels.count) * channelRowHeight
        guard !channels.isEmpty, (-14 ... width + 14).contains(point.x), (-8 ... height + 14).contains(point.y) else { return nil }
        let half = channelRowHeight / 2
        y = min(max(point.y, half), height - half)
        let index = Int(y / channelRowHeight)
        stream = channels[index]
        stretch = abs(y - (CGFloat(index) * channelRowHeight + half)) / half
    }
}

private struct ChannelStrip: View, Animatable {
    let motion: ChannelMotion
    var pull: CGFloat
    let holding: Bool
    let slide: ChannelSlide?
    let width: CGFloat
    let streams: [Stream]
    let active: Stream
    let interactive: Bool
    let textHeight: CGFloat
    let onCurrent: () -> Void
    let onSelect: (Stream) -> Void

    var animatableData: CGFloat {
        get { pull }
        set { pull = newValue }
    }

    private static let bottomInset: CGFloat = 6
    static func travel(_ count: Int) -> CGFloat { CGFloat(count - 1) * channelRowHeight + bottomInset }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = motion.progress
        let stretch = motion.stretch.width
        let fraction = min(max(p, 0), 1)
        let height = max(channelRowHeight - 2, channelRowHeight + Self.travel(streams.count) * p + pull)
        let radius = channelRowHeight / 2 + 6 * fraction + stretch / 3
        let labelHeight = textHeight + channelGap + channelLine.height
        let lineY = height - (channelRowHeight - labelHeight) / 2 - channelLine.height - Self.bottomInset * fraction
        let reveal = motion.reveal
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        ZStack(alignment: .top) {
            ZStack {
                if let slide {
                    // 行间略微拉长，滑动时不加位置补间，避免玻璃追在手指后面。
                    let distance = reduceMotion ? 0 : slide.stretch
                    let lensHeight = 32 + distance * 5
                    Capsule()
                        .fill(.white.opacity(0.05))
                        .frame(width: width + stretch - 8 - distance * 3, height: lensHeight)
                        .glassEffect(.clear.tint(.white.opacity(0.07)), in: .capsule)
                        .offset(y: slide.y - lensHeight / 2)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.84).combined(with: .opacity))
                }
            }
            .animation(slide == nil ? .easeOut(duration: 0.12) : .snappy(duration: 0.21, extraBounce: 0.05), value: slide != nil)
            .allowsHitTesting(false)
            VStack(spacing: 0) {
                Button(action: onCurrent) {
                    rowLabel(active, on: true)
                }
                .buttonStyle(.plain)
                // 系统把极快的两次点击合为一次按钮操作时，让第二次点击反向开合。
                .simultaneousGesture(TapGesture(count: 2).onEnded { onCurrent() }, isEnabled: active != .nearby || Locator.shared.city == nil)
                .accessibilityLabel(active.title)
                .accessibilityAddTraits(.isSelected)
                if reveal > 0 {
                    VStack(spacing: 0) {
                        ForEach(streams.dropFirst(), id: \.self) { stream in
                            Button { onSelect(stream) } label: { rowLabel(stream, on: false) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(stream.title)
                                .accessibilityHidden(!interactive)
                        }
                    }
                    .opacity(reveal)
                    .blur(radius: reduceMotion ? 0 : 1.68 * (1 - reveal))
                    .offset(y: reduceMotion ? 0 : -5 * (1 - reveal))
                    .allowsHitTesting(interactive && reveal > 0.9)
                    .transition(.identity)
                }
            }
            // 长按接管时取消按钮上待处理的轻点，避免松手又触发一次开合。
            .id(holding)
            .transition(.identity)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width + stretch, alignment: .top)
            .mask(alignment: .top) { Rectangle().frame(height: lineY) }

            Capsule()
                .fill(.white)
                .frame(width: channelLine.width + stretch / 3, height: channelLine.height)
                .offset(y: lineY)
                .allowsHitTesting(false)
        }
        .frame(width: width + stretch, height: height, alignment: .top)
        .clipShape(shape)
        .glassEffect(.regular.tint(.black.opacity(0.07)), in: shape)
        .offset(y: motion.stretch.height)
    }

    private func rowLabel(_ s: Stream, on: Bool) -> some View {
        let highlighted = slide.map { $0.stream == s } ?? on
        return VStack(spacing: channelGap) {
            ChannelTitle(stream: s, selected: on)
                .frame(height: textHeight)
                .foregroundStyle(highlighted ? .white : .white.opacity(0.73))
            Color.clear.frame(width: channelLine.width, height: channelLine.height)
        }
        .frame(maxWidth: .infinity)
        .frame(height: channelRowHeight)
        .contentShape(.rect)
    }
}
