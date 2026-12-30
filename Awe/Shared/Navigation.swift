// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 从通知点进来的单条作品
struct SinglePostScreen: View {
    var isFront = true
    @State private var model: FeedModel

    init(id: String, isFront: Bool) {
        self.isFront = isFront
        _model = State(initialValue: FeedModel { _ in ([try await AweClient.shared.post(id)], nil) })
    }

    var body: some View { WatchScreen(model: model, isFront: isFront) }
}

/// 分页列表的数据：主页、收藏、搜索结果共用
@MainActor
@Observable
final class Paged<Item: Identifiable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var error: AweError?
    private(set) var hasLoaded = false
    @ObservationIgnored private(set) var cursor: String?
    @ObservationIgnored private var generation = 0
    private(set) var hasMore = true
    @ObservationIgnored let fetch: (String?) async throws -> Page<Item>

    /// items：手上已经有的，先放上，往下划再接着拉
    init(_ items: [Item] = [], fetch: @escaping (String?) async throws -> Page<Item>) {
        self.fetch = fetch
        self.items = items
        hasLoaded = !items.isEmpty
        cursor = items.isEmpty ? nil : "more"
    }

    func loadMore() async {
        guard !isLoading, hasMore else { return }
        let request = generation
        isLoading = true
        defer { if request == generation { isLoading = false } }
        do {
            let p = try await fetch(cursor)
            guard request == generation else { return }
            // 同一批里也可能有重复的
            var seen = Set(items.map(\.id))
            items += p.items.filter { seen.insert($0.id).inserted }
            cursor = p.next
            hasMore = p.next != nil && !(p.items.isEmpty && hasLoaded)
            error = nil
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            guard request == generation else { return }
            self.error = error as? AweError ?? .failed(error.localizedDescription)
            hasLoaded = true
        }
    }

    /// 换一批。新的来了才换掉旧的，中间不空着
    func refresh() async {
        guard !isLoading else { return }
        let request = generation
        isLoading = true
        defer { if request == generation { isLoading = false } }
        guard let p = try? await fetch(nil), request == generation, !p.items.isEmpty else { return }
        var seen = Set<Item.ID>()
        let fresh = p.items.filter { seen.insert($0.id).inserted }
        withAnimation(.smooth(duration: 0.3)) { items = fresh }
        cursor = p.next
        hasMore = p.next != nil
        error = nil
        hasLoaded = true
    }

    func reload() async {
        generation += 1
        isLoading = false
        items = []
        cursor = nil
        hasMore = true
        error = nil
        hasLoaded = false
        await loadMore()
    }

    func retry() async { error = nil; await loadMore() }
}

extension Paged where Item == Post {
    /// 从第几条起当成一条流来看、来听，拉到底了接着拉
    func feed(from i: Int, name: String) -> FeedModel {
        let m = FeedModel(posts: items, start: i, hasMore: hasMore) { _ in
            let before = Set(self.items.map(\.id))
            await self.loadMore()
            return (self.items.filter { !before.contains($0.id) }, self.hasMore ? "more" : nil)
        }
        m.name = name
        return m
    }
}

/// 主页、收藏里是一格格封面，搜索结果和「猜你想看」是卡片
struct PostGrid: View {
    let list: Paged<Post>
    enum Style {
        case covers, cards
        /// 图文笔记：宽屏上点开就带着正文和评论
        case notes
    }
    var style: Style = .covers
    var emptyText = "暂无作品"
    /// 这一批叫什么
    var name = "作品"
    /// 封面网格把「刚刚看过哪条」和滚动能力交给外面，用它在底下浮一个跳转按钮
    var resume: GridResume?
    @Namespace private var zoom
    @State private var shelf = Shelf()
    /// 从这个网格点开的那条流，current 就是刚刚看到的那条
    @State private var opened: FeedModel?
    @Environment(Router.self) private var router

    var body: some View {
        Group {
            if style == .covers { covers } else {
                CardWall(posts: list.items, shelf: shelf, zoom: zoom, open: open) { await list.loadMore() }
                    .task { if style == .notes, !list.hasLoaded { await list.loadMore() } }
            }
        }
        // 先撑出高度再放提示：空网格高度是 0，提示会被压没
        .frame(maxWidth: .infinity, minHeight: list.items.isEmpty ? 320 : 0, alignment: .top)
        .overlay { if list.items.isEmpty { state } }
    }

    private func open(_ i: Int) {
        let model = list.feed(from: i, name: name)
        model.opensDetail = style == .notes
        if resume != nil { opened = model }
        router.open(.watch(model, zoom))
    }

    private var watchedID: String? { opened?.current?.id }

    private var covers: some View {
        ScrollViewReader { proxy in
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118, maximum: 220), spacing: 1)], spacing: 1) {
                ForEach(Array(list.items.enumerated()), id: \.element.id) { i, post in cover(i, post) }
            }
            .onChange(of: watchedID, initial: true) { resume?.watched = watchedID }
            // 这个 reader 在外面那层 ScrollView 里，scrollTo 滚的就是整页
            .onAppear { resume?.scroll = { id in withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(id, anchor: .center) } } }
        }
    }

    private func cover(_ i: Int, _ post: Post) -> some View {
        let watched = post.id == watchedID
        return Button { open(i) } label: {
            RemoteImage(url: post.poster, pixels: 500)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    Label(post.likes.short, systemImage: "heart.fill")
                        .font(.caption2.weight(.medium)).labelStyle(.titleAndIcon).imageScale(.small)
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 2, y: 0.5)
                        .padding(.horizontal, 7).padding(.vertical, 6)
                }
                .overlay(alignment: .topLeading) {
                    if post.isPinned {
                        Text("置顶")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 8)
                            .frame(height: 18)
                            .background(.white, in: .capsule)
                            .padding(6)
                            .accessibilityLabel("置顶")
                    }
                }
                .overlay { if watched { WatchedMark() } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(post.id)
        .matchedTransitionSource(id: post.id, in: zoom) { $0.clipShape(.rect(cornerRadius: 0)) }
        .accessibilityLabel((watched ? "刚刚看过，" : "") + (post.isPinned ? "置顶，" : "") + post.caption)
        .onAppear { if post.id == list.items.last?.id { Task { await list.loadMore() } } }
    }

    @ViewBuilder private var state: some View {
        if let e = list.error {
            if case .needsLogin = e {
                ContentUnavailableView { Label("登录后查看", systemImage: "person.crop.circle") } actions: {
                    Button("登录") { router.showsLogin = true }.buttonStyle(.glass)
                }
            } else {
                ContentUnavailableView { Label("无法加载", systemImage: "wifi.exclamationmark") } description: { Text(e.localizedDescription) } actions: {
                    Button("重试") { Task { await list.retry() } }.buttonStyle(.glass)
                }
            }
        } else if list.hasLoaded, !list.isLoading {
            Text(emptyText).foregroundStyle(.secondary)
        } else { ProgressView() }
    }
}

/// 封面网格和外面那页之间传「刚刚看过哪条」和滚过去的能力
@MainActor
@Observable
final class GridResume {
    var watched: String?
    @ObservationIgnored var scroll: (String) -> Void = { _ in }
}

/// 盖在刚刚看过那条封面上的标记
private struct WatchedMark: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
            VStack(spacing: 5) {
                Image(systemName: "play.circle.fill").font(.system(size: 26))
                Text("刚刚看过").font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
        }
        .allowsHitTesting(false)
    }
}

extension View {
    /// 页面底下浮一个「刚刚看过」，点了滚回那条
    func watchedJump(_ resume: GridResume, bottom: CGFloat = 12) -> some View {
        overlay(alignment: .bottomTrailing) {
            if let id = resume.watched {
                Button { resume.scroll(id) } label: {
                    Label("刚刚看过", systemImage: "chevron.up").font(.footnote.weight(.semibold)).labelIconToTitleSpacing(4)
                        .padding(.horizontal, 14).frame(height: 40).contentShape(.capsule)
                }
                .buttonStyle(.plain).glassEffect(.regular.tint(.page.opacity(0.5)), in: .capsule)
                .padding(.trailing, 16).padding(.bottom, bottom)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: resume.watched)
    }
}
