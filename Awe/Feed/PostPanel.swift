// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

@MainActor
@Observable
final class CommentsModel {
    let post: Post
    private(set) var items: [Comment] = []
    private(set) var total: Int
    /// 按批存，展开一次是一批
    private(set) var replies: [String: [[Comment]]] = [:]
    private(set) var loadingReplies: Set<String> = []
    /// 正在收起的
    private(set) var closing: Set<String> = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    /// 在这里说过话的人
    var people: [Author] { var seen = Set<String>(); return items.map(\.author).filter { seen.insert($0.id).inserted } }
    private(set) var error: String?
    private var likes: [String: Bool] = [:]
    @ObservationIgnored private var cursor: String?
    @ObservationIgnored private var hasMore = true
    @ObservationIgnored private var replyCursor: [String: String?] = [:]
    @ObservationIgnored private let client = AweClient.shared
    /// 面板收起后保留的滚动位置。跟着模型在同一个视频内复用，换视频时随模型一起释放
    @ObservationIgnored var scrollPosition = ScrollPosition(idType: String.self)

    init(_ post: Post) { self.post = post; total = post.comments }

    func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let r = try await client.comments(post, cursor)
            let seen = Set(items.map(\.id))
            items += r.page.items.filter { !seen.contains($0.id) }
            total = max(r.total, items.count)
            cursor = r.page.next
            hasMore = r.page.next != nil && !r.page.items.isEmpty
            error = nil
            hasLoaded = true
        } catch is CancellationError {
            // 关闭面板打断了首次加载：下次打开接着拉
        } catch {
            self.error = error.localizedDescription
            hasLoaded = true
        }
    }

    func shown(_ c: Comment) -> Int { closing.contains(c.id) ? 0 : replies[c.id]?.joined().count ?? 0 }
    func remaining(_ c: Comment) -> Int { max(c.replyCount - shown(c), 0) }

    func expand(_ c: Comment) async {
        guard !loadingReplies.contains(c.id), !closing.contains(c.id) else { return }
        loadingReplies.insert(c.id)
        defer { loadingReplies.remove(c.id) }
        guard let p = try? await client.replies(post, to: c, replyCursor[c.id] ?? nil) else { return }
        let seen = Set((replies[c.id] ?? []).joined().map(\.id)), more = p.items.filter { !seen.contains($0.id) }
        if !more.isEmpty { withAnimation(.smooth(duration: 0.32)) { replies[c.id, default: []].append(more) } }
        replyCursor[c.id] = p.next
    }

    func collapse(_ c: Comment) {
        guard !closing.contains(c.id) else { return }
        // 移除中的视图不参与排版，会和下面的叠在一起。先在原地收到 0 再移除
        withAnimation(.smooth(duration: 0.32)) { _ = closing.insert(c.id) } completion: {
            self.replies[c.id] = nil
            self.replyCursor[c.id] = nil
            self.closing.remove(c.id)
        }
    }

    func isLiked(_ c: Comment) -> Bool { likes[c.id] ?? c.isLiked }
    func likeCount(_ c: Comment) -> Int { c.likes + (isLiked(c) ? 1 : 0) - (c.isLiked ? 1 : 0) }

    func toggleLike(_ c: Comment, router: Router) {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        let on = !isLiked(c)
        likes[c.id] = on
        Task { do { try await client.setLiked(c, on: post, on) } catch { likes[c.id] = !on; router.handle(error) } }
    }

    func send(_ text: String, _ image: Data?, to target: (thread: Comment, reply: Comment?)?) async throws {
        let c = try await client.send(text, image: image, on: post, thread: target?.thread, target: target?.reply)
        withAnimation(.smooth(duration: 0.3)) {
            if let t = target?.thread { replies[t.id, default: []].insert([c], at: 0) } else { items.insert(c, at: 0) }
        }
        total += 1
        Reactions.of(post).comments += 1
    }

    func delete(_ c: Comment, router: Router) {
        Task {
            do {
                try await client.delete(c)
                withAnimation(.smooth(duration: 0.3)) {
                    items.removeAll { $0.id == c.id }
                    for k in replies.keys { replies[k] = replies[k]?.map { $0.filter { $0.id != c.id } }.filter { !$0.isEmpty } }
                }
                total = max(total - 1, 0)
            } catch { router.handle(error) }
        }
    }
}

/// 玻璃条打开之后的样子：完整文案、几个动作，往下就是评论。
/// 窄屏上是系统半屏面板，展开的 Duo 上停在视频旁边，内容是同一份
struct PostPanel: View {
    let post: Post
    let feed: FeedModel
    var close: () -> Void
    /// 自己占一块屏幕，不是贴着底边的面板
    var isDocked = false
    /// 输入框离底边多远，半折时要和左页的进度条对齐
    var bottomGap: CGFloat?
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @Bindable private var model: CommentsModel
    @State private var draft = Draft()
    @State private var target: (thread: Comment, reply: Comment?)?
    @State private var isSending = false
    @State private var picture: Comment.Picture?
    @State private var attachment: Data?
    /// 拉到顶时右上角是系统的时间和电量，头一行让开它
    @State private var strip: CGFloat = 0

    init(post: Post, model: FeedModel, isDocked: Bool = false, bottomGap: CGFloat? = nil, close: @escaping () -> Void) {
        self.isDocked = isDocked
        self.bottomGap = bottomGap
        self.post = post
        self.feed = model
        self.close = close
        self.model = model.comments(for: post)
    }

    private func openAuthor(_ a: Author) { close(); router.open(.author(a)) }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    PostHeader(post: post, model: feed, strip: strip, openAuthor: openAuthor) { close(); router.open(.settings) }
                        .padding(.horizontal, 20).padding(.bottom, 14)
                        .id("post-header")
                    ForEach(model.items) { c in
                        thread(c, scroll).id(c.id)
                            .onAppear { if c.id == model.items.last?.id { Task { await model.loadMore() } } }
                    }
                    if model.isLoading { ProgressView().frame(maxWidth: .infinity).padding(24).id("post-loading") }
                    if model.items.isEmpty, model.hasLoaded, !model.isLoading { empty.padding(.top, 20).id("post-empty") }
                }
                .padding(.bottom, 8)
                .scrollTargetLayout()
            }
            .scrollPosition($model.scrollPosition)
        }
        .contentMargins(.top, 28, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom) { composer }
        // Duo 外屏右侧的系统栏只在上半截，面板里不用给它让位；底下也一直铺到面板边上
        .ignoresSafeArea(.container, edges: isDocked ? [] : [.horizontal, .bottom])
        .onGeometryChange(for: CGFloat.self) { !isDocked && $0.frame(in: .global).minY < 120 ? $0.safeAreaInsets.trailing : 0 } action: { new in
            withAnimation(.smooth(duration: 0.25)) { strip = new }
        }
        .onAppear { client.warmUp() }
        .task(id: ObjectIdentifier(model)) { if !model.hasLoaded { await model.loadMore() } }
        .fullScreenCover(item: $picture) { PictureViewer(url: $0.full ?? $0.thumb) }
        .hostsLogin()
    }

    @ViewBuilder private var empty: some View {
        if let e = model.error {
            ContentUnavailableView { Label("无法加载评论", systemImage: "wifi.exclamationmark") } description: { Text(e) } actions: {
                Button("重试") { Task { await model.loadMore() } }.buttonStyle(.glass)
            }
        } else { ContentUnavailableView("暂无评论", systemImage: "bubble") }
    }

    /// 一条评论连同它的回复是一个整体。回复像拉窗帘一样往下展开，底下的跟着让位，不会叠在一起
    private func thread(_ c: Comment, _ scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row(c, in: c, small: false)
            ForEach(model.replies[c.id] ?? [], id: \.first?.id) { batch in
                VStack(alignment: .leading, spacing: 0) { ForEach(batch) { row($0, in: c, small: true) } }
                    .curtain(model.closing.contains(c.id) ? 0 : 1)
                    .transition(.asymmetric(insertion: .curtain, removal: .identity))
            }
            if c.replyCount > 0 { more(c, scroll) }
        }
    }

    /// 长串回复收起后，原来那条评论可能早就滚出去了，跟着滚回到它
    private func fold(_ c: Comment, _ scroll: ScrollViewProxy) {
        model.collapse(c)
        withAnimation(.smooth(duration: 0.32)) { scroll.scrollTo(c.id) }
    }

    /// 整行都能点
    private func more(_ c: Comment, _ scroll: ScrollViewProxy) -> some View {
        let shown = model.shown(c), rest = model.remaining(c)
        return HStack(spacing: 0) {
            Button { if rest > 0 { Task { await model.expand(c) } } else { fold(c, scroll) } } label: {
                HStack(spacing: 6) {
                    Capsule().fill(.quaternary).frame(width: 22, height: 1).padding(.trailing, 4)
                    Text(rest == 0 ? "收起" : shown == 0 ? "展开 \(rest) 条回复" : "展开更多").contentTransition(.identity)
                    ZStack {
                        if model.loadingReplies.contains(c.id) { ProgressView().controlSize(.mini) } else {
                            Image(systemName: "chevron.down").imageScale(.small).rotationEffect(.degrees(rest == 0 ? 180 : 0))
                        }
                    }
                    .frame(width: 16)
                }
                .padding(.leading, 68)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            if shown > 0, rest > 0 {
                Button { fold(c, scroll) } label: { Text("收起").padding(.horizontal, 20).frame(minHeight: 44).contentShape(.rect) }
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
    }

    private func reply(to c: Comment, in thread: Comment) {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        target = (thread, c.id == thread.id ? nil : c)
        draft.focus()
    }

    /// 头像 36、文字从 68 开始，回复的头像跟上一级的文字对齐
    private func row(_ c: Comment, in thread: Comment, small: Bool) -> some View {
        HStack(alignment: .top, spacing: small ? 9 : 12) {
            Button { openAuthor(c.author) } label: { Avatar(url: c.author.avatar, size: small ? 27 : 36) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(c.author.name)
                    if c.author.id == post.author.id { Text("作者").foregroundStyle(Color.brand) }
                    if let to = c.replyToName { Image(systemName: "arrowtriangle.right.fill").imageScale(.small); Text(to) }
                }
                .font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                if !c.text.isEmpty { RichText(c.text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true) }
                if !c.pictures.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(c.pictures, id: \.self) { p in
                            Button { picture = p } label: {
                                RemoteImage(url: p.thumb, pixels: 400)
                                    .frame(width: min(max(120 * p.aspect, 70), 180), height: 120)
                                    .clipShape(.rect(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
                HStack(spacing: 12) {
                    Text([c.date.relative, c.place].compactMap { $0 }.joined(separator: " · "))
                    Text("回复").fontWeight(.medium)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.top, 1)
            }
            Spacer(minLength: 4)
            Button { model.toggleLike(c, router: router) } label: {
                let on = model.isLiked(c)
                VStack(spacing: 2) {
                    Image(systemName: on ? "heart.fill" : "heart")
                        .font(.system(size: 17))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: on)
                    Text(model.likeCount(c) > 0 ? model.likeCount(c).short : " ").font(.caption2.monospacedDigit()).contentTransition(.numericText())
                }
                .foregroundStyle(on ? AnyShapeStyle(Color.brand) : AnyShapeStyle(.secondary))
                .frame(minWidth: 34, minHeight: 38)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: model.isLiked(c))
            .accessibilityLabel("赞")
        }
        .padding(.leading, small ? 68 : 20).padding(.trailing, 14).padding(.vertical, small ? 7 : 9)
        .contentShape(.rect)
        .onTapGesture { reply(to: c, in: thread) }
        .accessibilityAction(named: "回复") { reply(to: c, in: thread) }
        .contextMenu {
            Button("拷贝", systemImage: "doc.on.doc") { UIPasteboard.general.string = c.text }
            Button("回复", systemImage: "arrowshape.turn.up.left") { reply(to: c, in: thread) }
            if client.isMine(c) { Button("删除", systemImage: "trash", role: .destructive) { model.delete(c, router: router) } }
        }
    }

    private var composer: some View {
        Composer(placeholder: target.map { "回复 \(($0.reply ?? $0.thread).author.name)" } ?? "说点什么", draft: draft,
                 isSending: isSending, attachment: attachment, removeAttachment: { attachment = nil }, onPhoto: { attachment = $0 }, mentions: true, others: model.people,
                 bottom: bottomGap ?? (isDocked ? 8 : 16), allows: { client.session == .signedIn ? true : { router.showsLogin = true; return false }() }, send: send)
            .onChange(of: draft.isFocused) { _, on in
                if on {
                    if client.session != .signedIn { draft.blur(); router.showsLogin = true } else { client.composeBegan() }
                } else if draft.text.isEmpty, attachment == nil { target = nil }
            }
    }

    private func send() {
        let text = draft.trimmed, to = target, image = attachment
        guard !text.isEmpty || image != nil, !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await model.send(text, image, to: to)
                draft.clear()
                attachment = nil
                target = nil
                draft.blur()
            } catch { router.handle(error) }
        }
    }
}

/// 面板顶上：作者、完整文案、四个动作
/// 面板里的文案。太长就先收到四行，赞和收藏那一排不会被挤出去
private struct PanelCaption: View {
    let text: String
    @State private var isOpen = false
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RichText(text, size: 21).font(.body).textSelection(.enabled).lineLimit(isOpen ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
                .background(alignment: .top) {
                    RichText(text, size: 21).font(.body).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                }
            if isOpen || whole > shown + 2 {
                Button(isOpen ? "收起" : "展开") { withAnimation(.smooth(duration: 0.3)) { isOpen.toggle() } }
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.plain)
                    .frame(minHeight: 32).contentShape(.rect)
            }
        }
    }
}

private struct PostHeader: View {
    let post: Post
    let model: FeedModel
    var strip: CGFloat = 0
    let openAuthor: (Author) -> Void
    let openSettings: () -> Void
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var shares = false

    var body: some View {
        let r = Reactions.of(post)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button { openAuthor(post.author) } label: {
                    HStack(spacing: 12) {
                        Avatar(url: post.author.avatar, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(post.author.name).font(.headline).lineLimit(1)
                            PostMeta(post: post, declares: true).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                if !client.isMe(post.author) {
                    Button(r.isFollowed ? "已关注" : "关注") { r.toggleFollow(post, client: client, router: router) }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .foregroundStyle(r.isFollowed ? .secondary : .primary)
                        .sensoryFeedback(.success, trigger: r.isFollowed) { old, new in !old && new }
                }
            }
            .padding(.trailing, strip > 40 ? strip - 20 : 0)
            if !post.caption.isEmpty { PanelCaption(text: post.caption).id(post.id).padding(.trailing, strip > 40 ? strip - 20 : 0) }
            // 点赞/收藏/分享已移到主页面进度条；更多里的互动已移到工具条
            Text(r.comments > 0 ? "\(r.comments.short) 条评论" : "评论").font(.headline).padding(.top, 4)
        }
    }

    private func action(_ symbol: String, _ text: String, _ name: String, tint: Color?, bounce: Int = 0, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { label(symbol, text, tint, bounce) }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: tint != nil)
            .accessibilityLabel(name)
            .accessibilityValue(text)
            .accessibilityAddTraits(tint != nil ? .isSelected : [])
    }

    private func label(_ symbol: String, _ text: String?, _ tint: Color?, _ bounce: Int = 0) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(tint ?? .primary)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: tint != nil)
                .symbolEffect(.bounce, options: .speed(1.6), value: bounce)
                .frame(height: 24)
            if let text { Text(text).font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.secondary).contentTransition(.numericText()) }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: text == nil ? 40 : .infinity, minHeight: 44, alignment: text == nil ? .trailing : .leading)
        .contentShape(.rect)
    }
}

/// 清晰度、倍速、保存、不感兴趣：系统菜单
private struct MoreMenu<Label: View>: View {
    let post: Post
    let model: FeedModel
    let openSettings: () -> Void
    @ViewBuilder var label: Label
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router

    var body: some View {
        let clock = model.pool.clock, tools = PostTools(post: post, model: model, client: client, router: router)
        Menu {
            if !post.isGallery {
                Section {
                    if !post.qualities.isEmpty {
                        Picker(selection: Binding(get: { clock.pendingQuality ?? clock.quality }, set: { model.pool.setQuality($0) })) {
                            ForEach([.auto] + post.qualities, id: \.self) { Text($0.title).tag($0) }
                        } label: { SwiftUI.Label("清晰度", systemImage: "sparkles.tv") }
                            .pickerStyle(.menu)
                    }
                    Picker(selection: Binding(get: { model.pool.rate }, set: { model.pool.rate = $0 })) {
                        ForEach(tools.rates, id: \.self) { Text($0 == 1 ? "正常" : $0.speed).tag($0) }
                    } label: { SwiftUI.Label("倍速", systemImage: "gauge.with.dots.needle.67percent") }
                        .pickerStyle(.menu)
                }
            }
            Button("保存到相册", systemImage: "square.and.arrow.down", action: tools.save)
            Button("不感兴趣", systemImage: "hand.thumbsdown", action: tools.dislike)
            Section { Button("设置", systemImage: "gearshape", action: openSettings) }
        } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
    }
}

extension Comment.Picture: @retroactive Identifiable { public var id: URL? { full ?? thumb } }

/// 看大图。往下拉，图跟着手指走、后面的页面透出来，拉够了松手就关
struct PictureViewer: View {
    let url: URL?
    var key = ""
    var data: Data?
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    /// 手指拉了多远，松手或者被系统打断就自己弹回去
    @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.35))) private var pull = CGSize.zero
    /// 拉够了，图自己往下走完
    @State private var fall: CGSize?

    var body: some View {
        let at = fall ?? pull, far = min(max(at.height, 0) / 320, 1)
        NavigationStack {
            Group { if let image { Image(uiImage: image).resizable().scaledToFit() } else { ProgressView() } }
                .scaleEffect(1 - far * 0.3)
                .offset(at)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.rect)
                .ignoresSafeArea()
                .gesture(DragGesture()
                    .updating($pull) { v, s, _ in if s != .zero || v.translation.height > 0 { s = v.translation } }
                    .onEnded { v in if v.translation.height > 110 || (v.translation.height > 20 && v.predictedEndTranslation.height > 320) { leave(from: v.translation) } })
                .containerBackground(.clear, for: .navigation)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭", systemImage: "xmark") { dismiss() } } }
        }
        .background { Color.black.opacity(1 - far).ignoresSafeArea() }
        .presentationBackground(.clear)
        .environment(\.colorScheme, .dark)
        .task {
            if let data { image = UIImage(data: data) } else if let url { image = await ImageStore.shared.image(url, pixels: 2400, key: key) }
        }
    }

    private func leave(from at: CGSize) {
        fall = at
        withAnimation(.easeIn(duration: 0.2)) { fall = CGSize(width: at.width, height: 1200) } completion: {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { dismiss() }
        }
    }
}

extension Date {
    /// 具体日期：12月28日 / 2025年12月28日，不再显示几天前
    var relative: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: self)
        let day = "\(c.month ?? 1)月\(c.day ?? 1)日"
        return c.year == Calendar.current.component(.year, from: .now) ? day : "\(c.year ?? 0)年\(day)"
    }
}
