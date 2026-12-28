// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 左下角的聊天。新的在最下面，往上翻就停住，回到底下接着滚
struct LiveChatList: View {
    let chat: LiveChat
    /// 正在往回翻时定住的那一刻
    @State private var held: [LiveChat.Message]?
    @State private var isTouching = false
    @State private var position = ScrollPosition(edge: .bottom)

    private var missed: Int {
        guard let last = held?.last?.id, let i = chat.messages.lastIndex(where: { $0.id == last }) else { return held == nil ? 0 : chat.messages.count }
        return chat.messages.count - 1 - i
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(held ?? chat.messages) { m in
                        LiveLine(message: m).transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 40)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: chat.messages.last, initial: true) { if held == nil, !isTouching { position.scrollTo(edge: .bottom) } }
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, _ in if held == nil { position.scrollTo(edge: .bottom) } }
            .onScrollPhaseChange { _, phase in isTouching = phase == .tracking || phase == .interacting || phase == .decelerating }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height > $0.contentSize.height - 24 } action: { _, atEnd in
                if atEnd { held = nil } else if isTouching, held == nil { held = chat.messages }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 40)
                    Color.black
                }
            }
            .overlay(alignment: .bottomLeading) {
                if missed > 0 {
                    Button("\(missed) 条新消息", systemImage: "chevron.down") { held = nil; withAnimation(.smooth(duration: 0.3)) { position.scrollTo(edge: .bottom) } }
                        .font(.footnote.weight(.medium)).monospacedDigit().buttonStyle(.plain)
                        .padding(.horizontal, 14).frame(height: 34).contentShape(.capsule)
                        .glassEffect(.regular, in: .capsule)
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.2), value: missed > 0)
            // 谁来了、谁点了赞，只留最新一条
            if let p = chat.passing {
                Text("\(Text(p.name).foregroundStyle(LiveLine.nameColor))  \(p.text)").font(.footnote).lineLimit(1)
                    .bubble().id(p.id).transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .animation(.smooth(duration: 0.25), value: chat.messages.last)
        .animation(.smooth(duration: 0.25), value: chat.passing?.id)
    }
}

/// 一条聊天：牌子、名字、内容，垫一层很淡的底，浅色画面上也看得清
private struct LiveLine: View {
    let message: LiveChat.Message
    /// 抖音直播间里名字的浅蓝
    static let nameColor = Color(red: 0.6, green: 0.89, blue: 1)

    var body: some View {
        let m = message, name = Text(m.name.isEmpty ? "" : "\(m.name)  ").foregroundStyle(Self.nameColor)
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            ForEach(m.badges, id: \.self) { b in
                LiveImage(url: b.url).frame(width: 15 * min(b.aspect, 4), height: 15).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            }
            switch m.kind {
            case .chat: RichText(m.text, size: 18, lead: name).font(.subheadline).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            case .sticker, .gift:
                Text("\(name)\(m.kind == .gift || m.image == nil ? m.text : "")").font(.subheadline).lineLimit(1)
                if let u = m.image {
                    let side: CGFloat = m.kind == .gift ? 22 : 40
                    LiveImage(url: u).frame(width: side, height: side).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                }
                if m.count > 1 { Text("×\(m.count)").font(.subheadline.weight(.semibold).monospacedDigit()).contentTransition(.numericText()) }
            case .notice: Text("\(name)\(m.text)").font(.footnote).lineLimit(2)
            }
        }
        .bubble()
    }
}

private extension View {
    func bubble() -> some View {
        padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.36), in: .rect(cornerRadius: 14))
    }
}

/// 礼物图、大表情、牌子：透明底，没下来之前不占灰块
private struct LiveImage: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group { if let image = image ?? ImageStore.shared.cached(url, pixels: 120) { Image(uiImage: image).resizable().scaledToFit() } else { Color.clear } }
            .task(id: url) { image = await ImageStore.shared.image(url, pixels: 120) }
    }
}

/// 弹幕样式的聊天，从画面上飞过去
struct FlyingChat: UIViewRepresentable {
    let chat: LiveChat
    let topInset: CGFloat
    /// 右边被系统栏占掉的宽度
    let right: CGFloat
    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ v: Host, context: Context) {
        v.right = right
        v.lines.fades = right > 0
        v.lines.topInset = topInset
        // 读一下列表，有新消息就会再进来
        _ = chat.messages.last
        v.lines.flow(chat)
    }

    final class Host: UIView {
        let lines = DanmakuView()
        var right: CGFloat = 0 { didSet { if right != oldValue { setNeedsLayout() } } }
        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; addSubview(lines) }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() { super.layoutSubviews(); lines.frame = CGRect(x: 0, y: 0, width: bounds.width - right, height: bounds.height) }
    }
}
