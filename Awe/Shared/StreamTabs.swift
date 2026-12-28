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
    @State private var isShown = false
    @State private var picksCity = false

    var body: some View {
        ZStack {
            if isShown || isSwiping {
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
            guard started, !isSwiping else { started = true; isShown = isSwiping; return }
            isShown = true
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { isShown = false }
        }
    }

    /// 刚打开不闪，换了才闪
    @State private var started = false
}
