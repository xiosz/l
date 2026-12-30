// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import PhotosUI
import SwiftUI

/// 评论和私信共用的输入条：图片、文字、表情、发送
struct Composer: View {
    let placeholder: String
    let draft: Draft
    var isSending = false
    /// 已经选好、等着一起发出去的图
    var attachment: Data?
    var removeAttachment: () -> Void = {}
    /// 选好图片，已转成 JPEG
    var onPhoto: ((Data) -> Void)?
    /// 能不能 @ 人：按 @ 键或自己打 @，列出关注的人
    var mentions = false
    /// 关注的人拿不到时，拿这些人顶上（评论区里说过话的）
    var others: [Author] = []
    /// 键盘没出来时离底边多远
    var bottom: CGFloat = 8
    /// 打开相册或表情之前问一声，没登录就拦下
    var allows: () -> Bool = { true }
    let send: () -> Void

    @State private var showsEmoticons = false
    @State private var picking = false
    /// 空的是还没拉
    @State private var friends: [Author]?
    @State private var picked: PhotosPickerItem?

    private var canSend: Bool { attachment != nil || !draft.trimmed.isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            if draft.mention != nil, mentions, friends == nil || !suggested.isEmpty { people.transition(.move(edge: .bottom).combined(with: .opacity)) }
            if let attachment, let image = UIImage(data: attachment) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 72, height: 72).clipShape(.rect(cornerRadius: 14))
                    .overlay(alignment: .topTrailing) {
                        Button("移除图片", systemImage: "xmark", action: removeAttachment)
                            .labelStyle(.iconOnly).font(.caption2.bold()).buttonStyle(.plain).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(.black.opacity(0.6), in: .circle).padding(4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            GlassEffectContainer {
                HStack(alignment: .bottom, spacing: 8) {
                    if onPhoto != nil {
                        Button("图片", systemImage: "photo") { if allows() { picking = true } }
                            .labelStyle(.iconOnly).font(.system(size: 17, weight: .medium)).buttonStyle(.plain)
                            .frame(width: 44, height: 44).contentShape(.circle)
                            .glassEffect(.regular, in: .circle)
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        EmoticonField(draft: draft, placeholder: placeholder) { if canSend, !isSending { send() } }
                            .padding(.leading, 16).padding(.vertical, 11)
                        if mentions {
                            Button("提到某人", systemImage: "at") { if allows() { draft.focus(); if draft.mention == nil { draft.insert("@") } } }
                                .labelStyle(.iconOnly).font(.system(size: 18)).foregroundStyle(.secondary).buttonStyle(.plain)
                                .frame(width: 36, height: 44).contentShape(.rect)
                        }
                        Button(showsEmoticons ? "键盘" : "表情", systemImage: showsEmoticons ? "keyboard" : "face.smiling") { toggleEmoticons() }
                            .labelStyle(.iconOnly).font(.system(size: 19)).foregroundStyle(.secondary).buttonStyle(.plain)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .frame(minHeight: 44)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    if canSend {
                        Button(action: send) {
                            Group { if isSending { ProgressView() } else { Image(systemName: "arrow.up").fontWeight(.semibold).foregroundStyle(.page) } }
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.glassProminent).buttonBorderShape(.circle)
                        .disabled(isSending)
                        .accessibilityLabel("发送")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
            if showsEmoticons { EmoticonGrid { draft.insert($0) } delete: { draft.deleteBackward() }.transition(.move(edge: .bottom).combined(with: .opacity))
                // 翻表情翻到顶再往下拉，别把整个面板关掉
                .interactiveDismissDisabled() }
        }
        .avoidsCamera()
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, draft.isFocused ? 8 : bottom)
        .animation(.snappy(duration: 0.22), value: canSend)
        .animation(.smooth(duration: 0.28), value: showsEmoticons)
        .animation(.smooth(duration: 0.22), value: suggested.map(\.id))
        .task(id: draft.mention != nil) { if mentions, draft.mention != nil, friends?.isEmpty != false { friends = await AweClient.shared.friends() } }
        .onChange(of: draft.isFocused) { _, on in if on { showsEmoticons = false } }
        .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let raw = try? await item.loadTransferable(type: Data.self) else { return }
                let data = await Task.detached { ImageStore.jpeg(raw) }.value
                if let data { onPhoto?(data) }
            }
        }
    }

    private var suggested: [Author] {
        guard mentions, let q = draft.mention else { return [] }
        let all = friends.flatMap { $0.isEmpty ? others : $0 } ?? []
        return q.isEmpty ? all : all.filter { $0.name.localizedStandardContains(q) }
    }

    private var people: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                if friends == nil { ProgressView().frame(height: 62).padding(.horizontal, 8) }
                ForEach(suggested) { f in
                    Button { draft.complete(mention: f.name) } label: {
                        VStack(spacing: 5) {
                            Avatar(url: f.avatar, size: 44)
                            Text(f.name).font(.caption2).lineLimit(1).frame(width: 56)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
        .clipShape(.rect(cornerRadius: 24))
        .background(.page.opacity(0.4), in: .rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }

    private func toggleEmoticons() {
        guard allows() else { return }
        if showsEmoticons { showsEmoticons = false; draft.focus() } else { draft.blur(); showsEmoticons = true }
    }
}

struct EmoticonGrid: View {
    let insert: (String) -> Void
    let delete: () -> Void
    var body: some View {
        let items = Emoticons.shared.items
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 6) {
                ForEach(items) { e in
                    Button { insert(e.code) } label: { EmoticonImage(url: e.url).frame(width: 32, height: 32).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(e.code)
                }
            }
            .padding(.bottom, 52)
        }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, 8).contentMargins(.top, 10)
        .frame(height: 246)
        .overlay { if items.isEmpty { ProgressView() } }
        .overlay(alignment: .bottomTrailing) {
            Button("删除", systemImage: "delete.left", action: delete)
                .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.capsule).buttonRepeatBehavior(.enabled)
                .padding(10)
        }
        .clipShape(.rect(cornerRadius: 28))
        .background(.page.opacity(0.4), in: .rect(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .onAppear { Emoticons.shared.loadIfNeeded() }
    }
}

/// 表情是透明底的小图，不垫灰底
private struct EmoticonImage: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group { if let i = image ?? ImageStore.shared.cached(url, pixels: 96) { Image(uiImage: i).resizable().scaledToFit() } else { Color.clear } }
            .task(id: url) { image = await ImageStore.shared.image(url, pixels: 96) }
    }
}
