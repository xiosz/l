// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 一条可以上下划的作品流：推荐、关注、某个人的作品、搜索结果都用它。
@MainActor
@Observable
final class FeedModel: Hashable {
    nonisolated static func == (a: FeedModel, b: FeedModel) -> Bool { a === b }
    nonisolated func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    enum Phase: Equatable { case loading, ready, empty, needsLogin, failed(String) }

    private(set) var posts: [Post]
    private(set) var phase: Phase
    private(set) var index = 0 {
        didSet { if oldValue != index { commentCache = nil } }
    }
    var current: Post? { posts.indices.contains(index) ? posts[index] : nil }

    @ObservationIgnored let pool = PlayerPool()
    @ObservationIgnored private let fetch: (String?) async throws -> ([Post], String?)
    @ObservationIgnored private var cursor: String?
    private(set) var hasMore = true
    @ObservationIgnored private var loading = false
    /// 换账号或城市后，旧请求不能写回数据或释放新请求的加载锁。
    @ObservationIgnored private var epoch = 0
    /// 没看完的留到下次启动接着看
    @ObservationIgnored private var resumes = false
    /// 界面要刷新列表时调用（重新拉取 / 插入 / 删除）
    @ObservationIgnored var onChange: ((_ reset: Bool) -> Void)?
    /// 当前视频的评论区（含滚动位置）。面板关掉也留着，刷到下一条时释放
    @ObservationIgnored private var commentCache: CommentsModel?

    /// 宽屏上打开就带着正文和评论，看图文笔记用
    @ObservationIgnored var opensDetail = false

    /// 这条流叫什么，听的时候写在上面
    @ObservationIgnored var name = "这一条"
    /// 有看视频的页面放着它
    @ObservationIgnored var isShown = false

    /// 往前或往后翻一条
    @ObservationIgnored var onStep: ((Int) -> Void)?
    /// 把放大的画面还原
    @ObservationIgnored var onUnzoom: (() -> Void)?

    init(posts: [Post] = [], start: Int = 0, cursor: String? = nil, hasMore: Bool = true,
         fetch: @escaping (String?) async throws -> ([Post], String?)) {
        self.posts = posts
        self.fetch = fetch
        self.cursor = cursor
        self.hasMore = hasMore
        index = start
        phase = posts.isEmpty ? .loading : .ready
    }

    static func recommended(_ client: AweClient) -> FeedModel {
        #if DEBUG
        // 放一个本地测试视频：量声音用
        if let path = ProcessInfo.processInfo.environment["AWE_FILE"], !path.isEmpty {
            let posts = path.split(separator: ",").map { Post.file(URL(fileURLWithPath: String($0)), duration: 60) }
            return FeedModel(posts: posts, hasMore: false) { _ in ([], nil) }
        }
        // 调试图文用：多拉几批，只留图文
        if let kind = ProcessInfo.processInfo.environment["AWE_GALLERY"], !kind.isEmpty {
            // live：只要带实况短片的
            let fits: @Sendable (Post) -> Bool = { $0.isGallery && (kind != "live" || $0.clips.contains { $0 != nil }) }
            return FeedModel { _ in
                // 直接给作品 ID，逗号隔开
                if kind.count > 10 {
                    var out: [Post] = []
                    for id in kind.split(separator: ",") { if let p = try? await client.post(String(id)) { out.append(p) } }
                    print("DDGALLERY found \(out.count)")
                    return (out, nil)
                }
                // 推荐流里没有图文，从这些作者的主页里找
                var out: [Post] = [], n = 0
                // 一批作者里可能一个发图文的都没有，多找几批
                for _ in 0..<(kind == "live" ? 10 : 5) where out.count < (kind == "live" ? 2 : 4) {
                    let authors = try await client.recommended().map(\.author)
                    await withTaskGroup(of: [Post].self) { g in
                        for a in authors { g.addTask { (try? await client.posts(of: a, nil))?.items ?? [] } }
                        for await more in g { n += more.count; out += more.filter(fits).prefix(2) }
                    }
                }
                print("DDGALLERY found \(out.count)/\(n) " + out.map { "\($0.id):\($0.images.count)/\($0.clips.compactMap { $0 }.count)" }.joined(separator: " "))
                return (out, "more")
            }
        }
        #endif
        // 推荐没有游标，每次请求都是新的一批
        let m = FeedModel(posts: Resume.load()) { _ in
            // 接口会把看过的又给回来，去掉；整批都看过就再要一批
            var last: [Post] = []
            for _ in 0..<4 {
                last = try await client.recommended()
                let fresh = last.filter { !Seen.contains($0) }
                #if DEBUG
                print("DDREC \(last.count) 条，没看过 \(fresh.count)：" + last.map { "\($0.id.suffix(6))/\(Int($0.duration))s" }.joined(separator: " "))
                #endif
                if !fresh.isEmpty { return (fresh, "more") }
            }
            return (last, "more")
        }
        m.resumes = true
        return m
    }

    static func following(_ client: AweClient) -> FeedModel {
        FeedModel { c in let p = try await client.following(c); return (p.items, p.next) }
    }

    static func live(_ client: AweClient) -> FeedModel {
        FeedModel { c in (try await client.livePosts(reset: c == nil), "more") }
    }

    static func nearby(_ client: AweClient) -> FeedModel {
        FeedModel { _ in
            guard let city = Locator.shared.city else { return ([], nil) }
            return (try await client.nearby(city), "more")
        }
    }

    func comments(for post: Post) -> CommentsModel {
        if let commentCache, commentCache.post.id == post.id { return commentCache }
        let model = CommentsModel(post)
        commentCache = model
        return model
    }

    func loadIfNeeded() async { if posts.isEmpty, phase != .needsLogin { await reload() } }

    func reload() async {
        guard !loading else { return }
        let mine = epoch
        loading = true
        defer { if mine == epoch { loading = false } }
        if posts.isEmpty { phase = .loading }
        do {
            let r = try await fetch(nil)
            guard mine == epoch else { return }
            pool.stop()
            // 同一批里也会有重复的
            var seen = Set<String>()
            posts = r.0.filter { seen.insert($0.id).inserted }
            cursor = r.1
            hasMore = r.1 != nil
            index = 0
            phase = posts.isEmpty ? .empty : .ready
            commentCache = nil
            onChange?(true)
        } catch is CancellationError {
        } catch {
            guard mine == epoch else { return }
            if case AweError.needsLogin = error { phase = .needsLogin }
            else if posts.isEmpty { phase = .failed(error.localizedDescription) }
        }
    }

    /// 换了账号：正在看的这条照常放，后面的换成新账号的推荐
    func renew() async {
        epoch += 1
        loading = false
        // 换号后留着的这条，评论互动态按旧账号缓存着，清掉让重开时按新账号重拉
        commentCache = nil
        guard !posts.isEmpty else { await reload(); return }
        let mine = epoch
        loading = true
        defer { if mine == epoch { loading = false } }
        guard let r = try? await fetch(nil), mine == epoch else { return }
        let kept = posts.prefix(index + 1)
        var seen = Set(kept.map(\.id))
        posts = kept + r.0.filter { seen.insert($0.id).inserted }
        cursor = r.1
        hasMore = r.1 != nil
        onChange?(false)
    }

    func reset() {
        epoch += 1
        loading = false
        pool.stop()
        commentCache = nil
        posts = []
        cursor = nil
        hasMore = true
        index = 0
        phase = .loading
        onChange?(true)
    }

    /// 从墙上点开某一条
    func start(at i: Int) {
        if posts.indices.contains(i) { index = i }
    }

    func loadMore() async {
        guard !loading, hasMore else { return }
        loading = true
        let mine = epoch
        defer { if mine == epoch { loading = false } }
        guard let r = try? await fetch(cursor), mine == epoch else { return }
        var seen = Set(posts.map(\.id))
        posts += r.0.filter { seen.insert($0.id).inserted }
        hasMore = r.1 != nil && !r.0.isEmpty
        cursor = r.1
        onChange?(false)
    }

    /// 翻过半页就算换到了那一条
    func moved(to i: Int) {
        guard posts.indices.contains(i) else { return }
        let forward = i >= index
        if i != index { index = i }
        pool.focus(posts[i])
        Seen.add(posts[i])
        AweClient.shared.reportWatching(posts[i], previousSeen: !forward)
    }

    /// 小窗里自动翻到第 i 条：换当前条、记看过、上报，但不滚动列表（列表在后台，回来时再对齐）
    func advancePiP(to i: Int) {
        guard posts.indices.contains(i) else { return }
        index = i
        pool.pipAdvance(to: posts[i])
        Seen.add(posts[i])
        AweClient.shared.reportWatching(posts[i], previousSeen: false)
        // 再往后备一条能播的视频，下次翻就绪
        var j = i + 1
        while posts.indices.contains(j), posts[j].isGallery || posts[j].live != nil { j += 1 }
        pool.prepare(near: posts.indices.contains(j) ? [posts[j]] : [])
        if posts.count - i <= 5, hasMore { Task { await loadMore() } }
    }

    /// 停稳了：备好前后两条，快到底了就接着拉
    func settled(near: [Int]? = nil) {
        guard current != nil else { return }
        pool.prepare(near: (near ?? [index + 1, index - 1]).filter(posts.indices.contains).map { posts[$0] })
        Places.prepare(Array(posts.dropFirst(index + 1).prefix(2)))
        if resumes { Resume.save(Array(posts.dropFirst(index + 1).filter { !Seen.contains($0) }.prefix(4))) }
        if posts.count - index <= 5 { Task { await loadMore() } }
    }

    func remove(_ post: Post) {
        guard let i = posts.firstIndex(of: post) else { return }
        posts.remove(at: i)
        if index >= posts.count { index = max(posts.count - 1, 0) }
        if commentCache?.post.id != current?.id { commentCache = nil }
        onChange?(false)
    }
}
