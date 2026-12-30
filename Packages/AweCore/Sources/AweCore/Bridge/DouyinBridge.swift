// SPDX-License-Identifier: GPL-3.0-only
// 抖多：抖音第三方客户端。数据走抖音网页端接口，界面 / 播放全原生。
// - 一个看不见的 WKWebView（电脑版 UA）挂在抖音页面上，只当「签名代理」：在页面里发 XHR，
//   抖音自己的安全 SDK 自动补 a_bogus 等签名，签名算法跟着官方更新走，我们不用逆向。
// - 登录态与「网页版」共用 WKWebsiteDataStore.default()，在网页版登录后原生模式即带账号。
// - 推荐流：GET /aweme/v1/web/tab/feed/（网页首页「推荐」竖屏流，不用精选 module/feed）；
//   播放用 /aweme/v1/play/ 链接（302 到 CDN mp4，不需要 cookie，系统播放器直接播）。
// - 评论：GET /aweme/v1/web/comment/list/。
import QuartzCore
import SwiftUI
import Combine
import WebKit
import AVFoundation
import PhotosUI

// MARK: - 数据

struct DYAweme: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let desc: String
    let width: Double
    let height: Double
    let duration: Double
    let play: String?
    /// 抖音默认清晰度的地址（play 选了更高一档时才有）；高清起不来时备用
    var playAlt: String? = nil
    /// 秒开用的低码率地址（冷启动先放它，高清好了再换）
    var playFast: String? = nil
    /// 省流量档：≥540p 里码率最低的一档（多为 H.265，约为高清的一半），用流量时边下边播用它
    var playSaver: String? = nil
    var gears: [Gear]? = nil
    struct Gear: Codable, Equatable, Sendable {
        let res: Int
        let url: String
    }
    /// 选中的清晰度说明（调试日志用）
    var q: String? = nil
    let cover: String?
    /// 作者选的封面。首帧常常是黑的，列表里用这张
    var poster: String? = nil
    let images: [String]
    /// 实况照片：与 images 一一对应的短视频地址，非实况的那张为空串；整组都不是实况时为 nil
    var liveVideos: [String]? = nil
    let author: Author
    let stats: Stats
    let music: String
    /// 图文作品的背景音乐地址（视频作品不用它）
    var musicURL: String? = nil
    /// 背景音乐 id（收藏音乐用）、所属合集（收藏合集 / 看全集用）。旧缓存缺字段为空
    var musicID: String? = nil
    var mixID: String? = nil
    var mixName: String? = nil
    /// 该视频在你账号里是否已点赞 / 已收藏（未登录时一般没有这些字段）
    var userDigged: Int?
    let isCollect: Int?
    /// 0=视频 68=图文；上报观看时要带
    var awemeType: Int? = nil
    /// 抖音 digg / 批量取消接口的 item_type：107 = 西瓜视频 → 1，其余 0
    var diggItemType: Int { awemeType == 107 ? 1 : 0 }
    /// 作品原始发布时间（Unix 秒）；可选以兼容已保存的旧播放会话。
    var publishedAt: TimeInterval? = nil
    /// Optional work-level fields; old sessions remain decodable.
    var publicationCityCode: String? = nil
    var publicationCountry: String? = nil
    /// 保留平台返回的 AI 声明原文；没有标记不代表非 AI。
    var aiDeclaration: String? = nil
    /// Optional for compatibility with sessions saved before hashtag support.
    var hashtagNames: [String]? = nil
    /// 网页推荐里的广告（is_ads / raw_ad_data）。以前直接丢，现在保留并在简介下方标「广告」，设置可关（DYFeedExtras.adKey）
    var isAd: Bool? = nil
    /// 作者主页置顶作品（is_top）。旧缓存和普通列表没有这个字段
    var isTop: Int? = nil
    /// 推荐流里混进来的直播间卡片（cell_room）。有值时这一页是直播，不是视频。
    var live: FeedLive? = nil
    struct FeedLive: Codable, Hashable, Sendable {
        let roomID: String
        var webRid: String = ""
        let title: String
        let owner: String
        var avatar: String? = nil
        var cover: String? = nil
        var viewers: String = ""
        var hls: [String: String] = [:]
        var flv: [String: String] = [:]
        var portrait: Bool = true
        var def: String? = nil
        var ownerSec: String? = nil
        var ownerUID: String? = nil
        var ownerFollow: Int? = nil
    }
    /// 视频挂的商品（小黄车）。来自 anchor_info.extra；没有商品为 nil。可选以兼容旧会话。
    var product: Product? = nil
    struct Product: Codable, Hashable, Sendable {
        let id: String
        let title: String
        var image: String? = nil
        var sales: Int? = nil
        /// 抖音 App 打开商品页用的 promotion_id（多数情况等于 product_id）
        var promotionId: String? = nil
        /// 抖音官方商品详情页（ecom.douyin.com），网页能直接下单
        let detailURL: String
    }

    func publicationText(now: Date = Date()) -> String? {
        guard let publishedAt, publishedAt.isFinite, publishedAt > 0,
              publishedAt <= now.timeIntervalSince1970 else { return nil }
        let age = now.timeIntervalSince1970 - publishedAt
        if age < 60 { return "刚刚发布" }
        if age < 3600 { return "\(Int(age / 60))分钟前发布" }
        if age < 86400 { return "\(Int(age / 3600))小时前发布" }
        if age < 604800 { return "\(Int(age / 86400))天前发布" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date(timeIntervalSince1970: publishedAt)) + " 发布"
    }

    func metadataText(now: Date = Date()) -> String? {
        let parts = [isAd == true ? "广告" : nil, publicationText(now: now), aiDeclaration?.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    struct Author: Codable, Hashable { let name: String; let avatar: String?; let secUid: String?; var uid: String? = nil; var follow: Int? = nil; var follower: Int? = nil }
    struct Stats: Codable, Equatable { let digg: Int; let comment: Int; let collect: Int; let share: Int; var play: Int? = nil }

    /// 视频画面高宽比，不是界面方向。界面布局看容器尺寸 / size class。
    var isTallFrame: Bool { height > width * 1.05 }
    var videoAspect: Double {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 0 }
        return width / height
    }
    var webURL: URL { URL(string: "https://www.douyin.com/video/\(id)")! }
}

/// 点赞/收藏的结果：成功 / 没登录 / 其它失败（带原因）
enum DYActionResult {
    case ok
    case notLoggedIn
    case failed(String)
}

// BEGIN DYDiggEvaluation
struct DYActionResp: Decodable {
    let status: Int
    let statusCode: Int?
    let msg: String?
    var hooked: Bool? = nil
    var verify: String? = nil
    var bdt: Int? = nil
}

enum DYDiggOutcome: Equatable {
    case ok
    case notLoggedIn
    case needsVerify(String)
    case needsRearm(String)
    case failed(String)
}

enum DYDiggEvaluator {
    /// 严格校验点赞回执：拒绝「HTTP 200 空回执 / 缺 status_code」被误判为成功，并识别挂钩缺失 / 风控验证
    static func evaluate(_ r: DYActionResp) -> DYDiggOutcome {
        if r.statusCode == 8 || (r.msg ?? "").contains("未登录") {
            return .notLoggedIn
        }
        if r.status == 200, r.statusCode == 0 {
            return .ok
        }
        if let decision = r.verify?.trimmingCharacters(in: .whitespacesAndNewlines), !decision.isEmpty {
            return .needsVerify(decision)
        }
        if (r.bdt ?? 0) != 0 {
            let reason = r.msg?.isEmpty == false ? r.msg! : "请先完成安全验证"
            return .failed(reason)
        }
        if r.hooked == false || r.status == 403 {
            let reason = r.msg?.isEmpty == false ? r.msg! : "HTTP \(r.status)"
            return .needsRearm(reason)
        }
        if let msg = r.msg, !msg.isEmpty {
            return .failed(msg)
        }
        if r.status == 200 && r.statusCode == nil {
            DYLiveModel.log("DDACT digg 空响应")
            return .failed("点赞失败，请稍后重试")
        }
        return .failed("点赞失败（\(r.statusCode ?? r.status)）")
    }
}
// END DYDiggEvaluation

struct DYComment: Identifiable, Decodable, Equatable {
    let id: String
    let text: String
    let name: String
    let avatar: String?
    let digg: Int
    let time: Double
    let replies: Int
    let ip: String?
    /// 评论作者的 sec_uid，用来认出「这条是我发的」（能删）。缺字段时为空。
    var sec: String? = nil
    /// 这条评论在账号里是否已赞。缺字段当未赞。
    var userDigged: Int? = nil
    /// 评论配图（image_list）与表情包贴纸（sticker），缺字段为空
    var images: [DYCommentImage]? = nil
    var sticker: DYCommentImage? = nil
    /// 定位评论时接口随一级评论一起带回的楼中楼（只在 insert_ids 请求里有）
    var pinned: [DYComment]? = nil
    /// 楼中楼被 insert_ids 直接顶到一级列表时，它所属的一级评论 cid（回复它要用）
    var parent: String? = nil
    /// 稳定作者 UID 与精确被回复目标；缺字段时不得猜测送达。
    var uid: String? = nil
    var replyTo: String? = nil
    /// 接口直接给的被回复者昵称（楼中楼回复他人时），目标没加载出来时兜底显示
    var replyToName: String? = nil
}

/// 评论里的一张图：缩略图用于列表，原图用于点开全屏
struct DYCommentImage: Decodable, Equatable, Hashable {
    let thumb: String
    let full: String
    let w: Double
    let h: Double
}

struct DYLiveRoom: Identifiable, Decodable, Equatable {
    let id: String
    let webRid: String
    let title: String
    let owner: String
    let avatar: String?
    let cover: String?
    let viewers: String
    var hls: [String: String]      // FULL_HD1 / HD1 / SD1 / SD2
    var flv: [String: String]? = nil
    let portrait: Bool
    var def: String? = nil
    /// 主播 sec_uid / uid / 关注状态：直播间顶部「关注」和点主播进主页用。旧数据没有就是 nil。
    var ownerSec: String? = nil
    var ownerUID: String? = nil
    var ownerFollow: Int? = nil

    /// 直播间主播当作作者用：打开原生主页、关注都走视频作者同一套。没有 sec_uid 时返回 nil。
    var ownerAuthor: DYAweme.Author? {
        guard let sec = ownerSec, !sec.isEmpty else { return nil }
        return DYAweme.Author(name: owner, avatar: avatar, secUid: sec,
                              uid: ownerUID?.isEmpty == false ? ownerUID : nil, follow: ownerFollow)
    }

    /// 有没有 VLC 能快速起播的 H.264 FLV（compatibleLiveFLV 只留明确标成 H.264 的）
    var hasFLV: Bool { !(flv ?? [:]).isEmpty }

    var isAudioOnly: Bool {
        let urls = Array(hls.values) + Array((flv ?? [:]).values)
        return !urls.isEmpty && urls.allSatisfy { $0.contains("/radio/") }
    }

    var bestHLS: URL? {
        for k in ["HD1", "FULL_HD1", "SD2", "SD1"] { if let s = hls[k], let u = URL(string: s) { return u } }
        return hls.values.first.flatMap(URL.init(string:))
    }
    var webURL: URL { URL(string: "https://live.douyin.com/\(webRid)")! }

    /// 可播线路，从高清开始
    var liveStreams: [URL] {
        let flv = flv ?? [:]
        var seen = Set<URL>()
        return (["HD1", "FULL_HD1", "SD2", "SD1"] + flv.keys.sorted()).compactMap { flv[$0].flatMap(URL.init(string:)) }.filter { seen.insert($0).inserted }
    }
}

extension DYLiveRoom {
    var followMetadata: DYFollowMetadata {
        DYFollowMetadata(id: id, webRid: webRid, title: title, owner: owner, avatar: avatar, cover: cover, viewers: viewers, portrait: portrait,
                         ownerSec: ownerSec, ownerUID: ownerUID, ownerFollow: ownerFollow)
    }

    init(_ metadata: DYFollowMetadata) {
        self.init(id: metadata.id, webRid: metadata.webRid, title: metadata.title, owner: metadata.owner,
                  avatar: metadata.avatar, cover: metadata.cover, viewers: metadata.viewers, hls: [:], portrait: metadata.portrait,
                  ownerSec: metadata.ownerSec, ownerUID: metadata.ownerUID, ownerFollow: metadata.ownerFollow)
    }

    init(playback resolved: DYLiveRoom, fallback: DYLiveRoom) {
        let meta = resolved.followMetadata.fillingEmpty(from: fallback.followMetadata)
        self.init(id: meta.id, webRid: meta.webRid, title: meta.title, owner: meta.owner, avatar: meta.avatar,
                  cover: meta.cover, viewers: meta.viewers, hls: resolved.hls, flv: resolved.flv, portrait: meta.portrait, def: resolved.def,
                  ownerSec: meta.ownerSec, ownerUID: meta.ownerUID, ownerFollow: meta.ownerFollow)
    }
}

private struct DYLiveResp: Decodable { let status: Int; let items: [DYLiveRoom] }

struct DYFollowLiveResult: Equatable {
    var kind: DYFollowLiveKind
    var items: [DYLiveRoom]
    var status: Int
    var stats: DYFollowLiveStats?
    var fromCache = false
    var stale = false
}

private struct DYFollowLivePayload: Decodable {
    let status: Int
    let items: [DYLiveRoom]
    let stats: DYFollowLiveStats?
}

/// 直播专区（网页版「游戏」下的专区；id 取自 live.douyin.com/categorynew/4_103_1_<id>）
/// shortcut: 写死网页版游戏页上的几个专区，网页改版/要别的分类时再从页面里抓
struct DYLiveZone: Hashable {
    let id: String, type: String, name: String
    static let all: [DYLiveZone] = [
        ("1010017", "无畏契约"), ("1011032", "三角洲行动"), ("1010045", "王者荣耀"), ("1010014", "英雄联盟"),
        ("1010032", "和平精英"), ("1010037", "穿越火线"), ("1010026", "绝地求生"), ("1010146", "QQ飞车端游"),
    ].map { DYLiveZone(id: $0.0, type: "1", name: $0.1) }
}

private struct DYFeedPage: Decodable { let status: Int; let items: [DYAweme]; let hasMore: Bool; let msg: String?; var diag: String? = nil; var mix: String? = nil }
private struct DYCommentPage: Decodable { let status: Int; let items: [DYComment]; let cursor: Int; let hasMore: Bool; let total: Int; let msg: String? }

enum DYError: LocalizedError {
    case notReady, blocked(String), bad(String)
    var errorDescription: String? {
        switch self {
        case .notReady: "正在加载，请稍后再试"
        case .blocked: "加载失败，请稍后重试"
        case .bad(let m): m
        }
    }
}

// MARK: - 签名代理（隐藏网页）

@MainActor
final class DouyinBridge: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var ready = false
    /// 签名完成：签名页已加载、安全 SDK 已接管 XHR+fetch、本页登录凭证已刷新（/passport/token/beat/web）。
    /// 没完成前不许发评论。
    @Published private(set) var signReady = false
    /// 这一轮签名从什么时候开始（倒计时用）
    @Published private(set) var signStartedAt = Date()
    private var signGen = 0
    private var signPreparing = false
    /// 只在 `reload` 推进。界面用它清掉上一账号的关注直播，不代表登录态本身。
    @Published private(set) var followSession = 0
    @Published private(set) var authorFollowStates: [String: Bool] = [:]

    func rememberFollow(_ author: DYAweme.Author, followed: Bool) {
        if let sec = author.secUid, !sec.isEmpty { authorFollowStates[sec] = followed }
        if let uid = author.uid, !uid.isEmpty { authorFollowStates[uid] = followed }
    }
    /// 隐藏网页用到时才建：推荐流、评论这些走原生请求，不需要它。只刷视频时进程里没有 WebKit。
    private(set) var webIfLoaded: WKWebView?
    var web: WKWebView {
        if let webIfLoaded { return webIfLoaded }
        let w = Self.makeWeb()
        webIfLoaded = w
        w.navigationDelegate = self
        Self.attach(w)
        pageDead = false
        ready = false
        markSignPending()
        w.load(URLRequest(url: startURL))
        return w
    }

    /// 重新打开签名页；还没建过就现在建（建的时候自带一次加载）
    private func openPage() {
        if let webIfLoaded { webIfLoaded.load(URLRequest(url: startURL)) } else { _ = web }
    }

    /// 要挂在窗口里脚本才跑得动。放在最底层，被界面整个盖住。
    private static func attach(_ w: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first else { return }
        w.isUserInteractionEnabled = false
        w.accessibilityElementsHidden = true
        window.insertSubview(w, at: 0)
    }

    private final class ReadyWait {
        let resume: () -> Void
        var done = false
        init(_ cont: CheckedContinuation<Void, Never>) { resume = { cont.resume() } }
        func finish() {
            guard !done else { return }
            done = true
            resume()
        }
    }
    private var readyWaiters: [ReadyWait] = []
    private var pageFailCount = 0
    /// 网页内容进程已被回收、还没重开
    private var pageDead = false
    private var revivedAt = Date.distantPast

    private let startURL: URL
    private var liveContext: DouyinBridge?

    override convenience init() {
        self.init(startURL: URL(string: "https://www.douyin.com/jingxuan")!)
    }

    /// 主签名页（App 里第一个按默认地址建的桥）：转发面板的「复制短链」、收藏后的「加入收藏夹」这些没有直接拿到桥的地方用
    static weak var primary: DouyinBridge?

    init(startURL: URL) {
        self.startURL = startURL
        super.init()
        if Self.primary == nil, startURL.host == "www.douyin.com" { Self.primary = self }
    }

    private static func makeWeb() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        // 隐藏签名页只要接口，不要视频：⚠️ 不能设 allowsInlineMediaPlayback=false——
        // 抖音页自动播放时会弹系统全屏播放器盖住整个原生界面。改成允许内联 + 脚本禁掉所有媒体播放
        cfg.mediaTypesRequiringUserActionForPlayback = .all
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.userContentController.addUserScript(WKUserScript(source: noMediaJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        DYTrustLogin.install(in: cfg)   // 签名页上弹「是否保存登录信息？」也默认点「保存」
        DYLogoutBlock.install(in: cfg)  // 后台签名页无人操作，不许它自己调抖音登出
        cfg.userContentController.addUserScript(WKUserScript(source: beatWatchJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: cfg)
        w.customUserAgent = DouyinWeb.userAgent
        return w
    }

    func reload() {
        authorFollowStates = [:]
        // 登录态可能已换成别的账号：自己的 sec_uid 下次用到时重新读
        selfSecCache = nil
        followSessionCache.invalidate()
        followSession = followSessionCache.generation
        pageDead = false
        ready = false
        pageFailCount = 0
        markSignPending()
        webIfLoaded?.load(URLRequest(url: startURL))
        liveContext?.reload()
    }

    /// 直播专区请求在 live.douyin.com 的网页 SDK 中发出，共享真实登录态，避免跨域签名/请求被拒。
    private func callLive(_ body: String, args: [String: Any]) async throws -> Data {
        if liveContext == nil {
            liveContext = DouyinBridge(startURL: URL(string: "https://live.douyin.com/")!)
        }
        guard let context = liveContext else { throw DYError.notReady }
        return try await context.call(body, args: args, attempts: 1)
    }

    // WebKit 在后台回收页面后可以自行载入新文档，未必经过 reload()。
    // 仅在新文档实际替换旧页面时失效，取消导航不影响仍在使用的页面。
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pageDead = false
        guard startURL.host == "www.douyin.com" else { return }
        ready = false
        markSignPending()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let gen = signGen
        // 安全 SDK 在 load 之后还要初始化一小会儿
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.signGen == gen else { return }
            self.ready = true
            self.pageFailCount = 0
            self.releaseReadyWaiters()
            // 签名 SDK 完全挂好（XHR + fetch 都被接管）后再把整页 DOM 清空：隐藏页面不再持续渲染
            // （真机上 WebContent 曾占约 43% 一个核，手机发烫）。
            // 以前固定 1.2 秒就清：SDK 的 fetch 挂钩还没装上就被清掉，之后评论 POST 一律 200 空回执（发不出去）。
            Task { @MainActor in
                guard gen == self.signGen else { return }
                let hooked = await self.waitWriteHooks(seconds: 10)
                guard gen == self.signGen else { return }
                let state = await self.writeHookState()
                if hooked { await self.finishSigning(gen: gen) }
                guard gen == self.signGen else { return }
                self.web.evaluateJavaScript(Self.quietPageJS) { r, _ in
                    DYLiveModel.log("DDQUIET \(r.map { String(describing: $0) } ?? "nil") hooked=\(hooked) \(state) \(self.startURL.host ?? "")")
                }
            }
        }
    }


    /// 记下本页登录凭证刷新（/passport/token/beat/web）完成的时间。只读 Resource Timing，不碰 XHR/fetch
    /// （否则会干扰「SDK 是否接管」的判断），不记 URL 参数和内容。
    static let beatWatchJS = #"""
    (() => { try { window.__ddBeatAt = 0;
      const seen = l => { for (const e of l) if (/\/passport\/token\/beat\/web/.test(e.name) && e.responseEnd > 0) window.__ddBeatAt = Date.now(); };
      new PerformanceObserver(x => seen(x.getEntries())).observe({ type: 'resource', buffered: true }); } catch (e) {} })();
    """#

    private func markSignPending() {
        signGen += 1
        signStartedAt = Date()
        if signReady { signReady = false }
    }

    /// 实测的签名耗时（秒，平滑后），给「约 N 秒」用；没有记录时按 12 秒估
    static let signSecsKey = "douduo_sign_secs_v1"
    var signEstimateSecs: Double {
        let v = UserDefaults.standard.double(forKey: Self.signSecsKey)
        return v > 0 ? v : 12
    }
    /// 还要等几秒（至少 1；超过估计时返回 nil = 马上就好）
    func signSecondsLeft(now: Date = Date()) -> Int? {
        let left = signEstimateSecs - now.timeIntervalSince(signStartedAt)
        return left > 0.5 ? Int(left.rounded(.up)) : nil
    }

    /// 签名 SDK 挂好后，再等本页登录凭证刷新完（最多 12 秒，没等到也放行并记日志）
    private func finishSigning(gen: Int) async {
        guard startURL.host == "www.douyin.com", ready, gen == signGen, !signReady else { return }
        let t0 = Date()
        var beat = false
        while Date().timeIntervalSince(t0) < 12, gen == signGen {
            let at = (try? await web.evaluateJavaScript("window.__ddBeatAt || 0")) as? Double ?? 0
            if at > 0 { beat = true; break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        guard gen == signGen else { return }
        if beat { try? await Task.sleep(nanoseconds: 500_000_000) }  // 给 SDK 一点时间把新凭证落盘
        guard gen == signGen, !signReady else { return }
        signReady = true
        // 记下这次从开页到签名完成用了多久，下次的「约 N 秒」更准（新旧各半，限 3–30 秒）
        let took = min(max(Date().timeIntervalSince(signStartedAt), 3), 30)
        let old = UserDefaults.standard.double(forKey: Self.signSecsKey)
        UserDefaults.standard.set(old > 0 ? (old + took) / 2 : took, forKey: Self.signSecsKey)
        DYLiveModel.log("DDSIGN ready took=\(Int(took))s beat=\(beat ? 1 : 0) waitMs=\(Int(Date().timeIntervalSince(t0) * 1000))")
    }

    /// 用户点发送时签名还没完成：在后台把签名页准备好（挂钩没装上就重开），完成后 signReady 变 true
    func prepareSigning() async {
        guard !signReady, !signPreparing else { return }
        signPreparing = true
        defer { signPreparing = false }
        if await ensureWriteReady() { await finishSigning(gen: signGen) }
    }

    /// 页面安全 SDK 是否已同时接管 XHR 和 fetch（写接口签名靠它）
    private static let hookStateJS = #"""
    (() => { const n = f => { try { return !/native code/.test(f().toString()) } catch (e) { return false } };
      return 'a' + (typeof window.byted_acrawler !== 'undefined' ? 1 : 0) + 'x' + (n(() => XMLHttpRequest.prototype.send) ? 1 : 0)
        + 'f' + (n(() => window.fetch) ? 1 : 0); })()
    """#

    /// a1x1f1 = SDK 对象在、XHR 与 fetch 都已被接管
    func writeHookState() async -> String {
        ((try? await web.evaluateJavaScript(Self.hookStateJS)) as? String) ?? "?"
    }

    func writeHooksReady() async -> Bool { await writeHookState() == "a1x1f1" }

    @discardableResult
    func waitWriteHooks(seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await writeHooksReady() { return true }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return false
    }

    /// 写操作（发评论）前确认签名页完整：抖音安全 SDK 在 WKWebView 里每次加载不一定把 fetch 挂钩装上，
    /// 没装上的那一轮发评论会被抖音 200 空回执静默丢弃（真机日志：成功的发送全是 fetchHooked=true，失败的全是 false）。
    /// 这里只在发送前检查，没装全就重开签名页再等，最多 3 轮；不会重发已经发出的请求，所以不会重复评论。
    @discardableResult
    func ensureWriteReady() async -> Bool {
        // 原生登录的会话：写接口完全由 App 自己签名，不需要等网页签名页（以前这里会白等约 30 秒）
        if await MainActor.run(body: { DYNativeTicket.hasTicket }) { return true }
        revivePageIfDead()
        await waitReady()
        if await waitWriteHooks(seconds: 2) { return true }
        for round in 1...3 {
            // 只重开签名页本身：不动直播页、不清关注缓存（reload() 会让界面以为换了账号）
            ready = false
            markSignPending()
            openPage()
            await waitReady()
            if await waitWriteHooks(seconds: 8) {
                DYLiveModel.log("DDSEND rearm ok round=\(round)")
                return true
            }
        }
        DYLiveModel.log("DDSEND rearm gave-up")
        return false
    }

    /// 写请求被拒（403）后重开签名页一次，等挂钩装好再放行；原生登录的会话不经过签名页，直接放行。
    func rearmWritePage() async -> Bool {
        if await MainActor.run(body: { DYNativeTicket.hasTicket }) { return true }
        pageDead = false
        ready = false
        markSignPending()
        openPage()
        await waitReady()
        let ok = await waitWriteHooks(seconds: 8)
        DYLiveModel.log("DDSEND rearm-after-403 ok=\(ok)")
        return ok
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let s = action.request.url?.scheme?.lowercased() ?? ""
        decisionHandler(["http", "https", "about", "blob", "data"].contains(s) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        notePageLoadFailed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        notePageLoadFailed(error)
    }

    /// 首屏在权限弹窗期间失败时不要把 `waitReady` 挂死。取消（自己 reload 引起的 -999）忽略。
    private func notePageLoadFailed(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        DYLiveModel.log("DDPAGE fail code=\(ns.code) host=\(startURL.host ?? "")")
        guard !ready else { return }
        pageFailCount += 1
        if pageFailCount >= 3 { releaseReadyWaiters() }
    }

    /// 签名页还没就绪就再载一次。授权回到前台后调用，避免第一次加载失败后一直等不到 ready。
    func reloadIfStalled() {
        guard webIfLoaded != nil, !ready else { return }
        pageDead = false
        pageFailCount = 0
        ready = false
        markSignPending()
        openPage()
        DYLiveModel.log("DDPAGE reload stalled host=\(startURL.host ?? "")")
    }

    /// 网页内容进程被系统回收（多见于 App 在后台时）：页面已空，但 ready / signReady 仍是旧值，
    /// 之后的脚本只会报「unsupported type」。前台立即重开；后台或刚重开又被回收时，留到下次用到再开。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageDead = true
        ready = false
        markSignPending()
        let active = UIApplication.shared.applicationState == .active
        DYLiveModel.log("DDPAGE terminated active=\(active) host=\(startURL.host ?? "")")
        if active, Date().timeIntervalSince(revivedAt) > 10 { revivePageIfDead() }
    }

    /// 页面已被回收就重开签名页，返回是否真的重开了。没收到回收回调时，以「标着就绪却没有网址」判定。
    @discardableResult
    private func revivePageIfDead() -> Bool {
        guard startURL.host != nil, pageDead || (ready && webIfLoaded?.url == nil) else { return false }
        pageDead = false
        revivedAt = Date()
        ready = false
        pageFailCount = 0
        markSignPending()
        openPage()
        DYLiveModel.log("DDPAGE revive host=\(startURL.host ?? "")")
        return true
    }

    private func releaseReadyWaiters() {
        let waiting = readyWaiters
        readyWaiters.removeAll()
        waiting.forEach { $0.finish() }
    }

    private func waitReady() async {
        if ready { return }
        _ = web
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let wait = ReadyWait(cont)
            readyWaiters.append(wait)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, !wait.done else { return }
                self.readyWaiters.removeAll { $0 === wait }
                wait.finish()
                DYLiveModel.log("DDPAGE wait-timeout host=\(self.startURL.host ?? "")")
            }
        }
    }

    /// 在抖音页面里发请求（页面 SDK 自动签名），JS 端把大 JSON 裁成精简结构再回传
    func call(_ body: String, args: [String: Any], attempts: Int = 3) async throws -> Data {
        let isWrite = DYNativeJS.isWrite(body)
        let hasNativeTicket = DYNativeTicket.hasTicket
        // 读脚本和原生登录的写脚本优先在原生引擎里跑；原生票据写失败时绝不回落到 Safari 网页，防止双端环境混用伤登录态
        if DYNative.enabled, let name = DYNativeJS.name(of: body) {
            let started = Date()
            if let s = await DYNativeJS.shared.run(prelude: Self.requestJS, body: body, args: args, name: name),
               let d = s.data(using: .utf8) {
                let blocked = await MainActor.run { DYNative.lastReadCaptcha.map { $0.at >= started } ?? false }
                if !blocked || DYNative.nativeOnly || (isWrite && hasNativeTicket) { return d }
                DYLiveModel.log("DDNATIVEJS captcha-fallback name=\(name) → page")
            } else if DYNative.nativeOnly || (isWrite && hasNativeTicket) {
                DYLiveModel.log("DDNATIVEJS failed name=\(name)")
                throw DYError.bad("加载失败，请稍后重试")
            }
        } else if DYNative.nativeOnly, !DYNativeJS.isPageOnly(body), !isWrite {
            // 这段脚本依赖网页（DOM / 页面 SDK），原生跑不了：只走原生模式下照实报出来
            let tag = body.range(of: #"/(aweme|webcast|web)/v\d/[a-zA-Z0-9_/]+"#, options: .regularExpression).map { String(body[$0]) } ?? "页面脚本"
            DYLiveModel.log("DDNATIVEJS needs-page \(tag)")
            throw DYError.bad("加载失败，请稍后重试")
        }
        var lastErr: Error = DYError.notReady
        for attempt in 0..<attempts {
            let revived = revivePageIfDead()
            if revived || attempt == 0 { await waitReady() }
            // 刚重开的页面等安全 SDK 接管后再发，否则请求不带签名
            if revived { await waitWriteHooks(seconds: 6) }
            do {
                // 大响应（如消息列表 ~150KB）冷网络下求值慢，失败时记录真实错误码便于定位
                let r = try await web.callAsyncJavaScript(Self.requestJS + body, arguments: args, contentWorld: .page)
                guard let s = r as? String, let d = s.data(using: .utf8) else { throw DYError.bad("返回为空") }
                return d
            } catch {
                lastErr = error
                DYLiveModel.log("DDPAGE js-error \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription)")
                try? await Task.sleep(nanoseconds: UInt64(600_000_000 * (attempt + 1)))
            }
        }
        throw lastErr
    }

    private var refreshIndex = 1
    /// 首次安装时间要固定：以前每次请求都用「现在-15分钟」，服务端会当成刚装的新设备，推荐偏冷启动内容
    static let installTime: Int = {
        let k = "douyin_install_time_v1"
        let v = UserDefaults.standard.integer(forKey: k)
        if v > 0 { return v }
        let now = Int(Date().timeIntervalSince1970)
        UserDefaults.standard.set(now, forKey: k)
        return now
    }()

    /// 观看上报：跟网页版一样，起播时报播放(aweme/stats)、登录时写观看历史(history/write)。
    /// 不上报，账号就学不到你在抖多里看了什么，推荐会和 App 越走越远。
    func reportWatch(_ a: DYAweme, preID: String?, preSeen: Bool) async {
        let d = try? await call(Self.watchJS, args: [
            "id": a.id, "type": String(a.awemeType ?? 0), "author": a.author.uid ?? "",
            "pre": preID ?? "", "seen": preSeen ? "1" : "0"], attempts: 1)
    }
    /// 自己的 sec_uid（拉「喜欢」列表要用）
    var selfSecCache: String?

    /// 后台「真人方式」评论页也用同一份：只要评论区，不要视频声音和全屏
    static var composerNoMediaJS: String { noMediaJS }

    static let noMediaJS = """
    (() => {
      const P = HTMLMediaElement.prototype;
      P.play = function () { try { this.muted = true; this.pause(); } catch (e) {} return Promise.resolve(); };
      const V = HTMLVideoElement.prototype;
      // 签名页绝不能占用原生全屏播放器；部分网站会直接请求全屏而不调用 play()。
      V.webkitEnterFullscreen = V.webkitEnterFullScreen = function () {};
      for (const key of ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen']) {
        Element.prototype[key] = function () { return Promise.resolve(); };
      }
      const kill = () => document.querySelectorAll('video,audio').forEach(v => { try {
        v.muted = true; v.pause(); v.removeAttribute('autoplay'); v.preload = 'none';
        v.playsInline = true; v.setAttribute('playsinline', ''); v.setAttribute('webkit-playsinline', '');
      } catch (e) {} });
      const observe = () => {
        kill();
        if (document.documentElement) new MutationObserver(kill).observe(document.documentElement, { childList: true, subtree: true });
      };
      document.addEventListener('DOMContentLoaded', observe);
      if (document.documentElement) observe();
    })();
    """

    func fetchFeed() async throws -> (items: [DYAweme], hasMore: Bool) {
        await DYGuest.ensure()
        refreshIndex += 1
        let args: [String: Any] = ["refresh": String(refreshIndex), "install": String(Self.installTime),
                                   "pull": refreshIndex <= 2 ? "0" : "2"]
        let p = try JSONDecoder().decode(DYFeedPage.self, from: try await call(Self.tabFeedJS, args: args))
        DYLiveModel.log("DDFEED idx=\(refreshIndex) \(p.diag ?? "-") more=\(p.hasMore) msg=\(p.msg ?? "-")")
        if let mix = p.mix { DYLiveModel.log("DDFEEDMIX idx=\(refreshIndex) \(mix)") }
        guard p.status == 200 else { throw DYError.blocked("HTTP \(p.status)") }
        if p.items.isEmpty, let m = p.msg, !m.isEmpty { throw DYError.blocked(m) }
        return (p.items, p.hasMore)
    }

    /// 真点赞 / 取消喜欢（网页签名 SDK 或原生票据签名，禁止静默吞掉 200 空回执）
    func digg(_ id: String, like: Bool, itemType: Int = 0) async throws -> DYActionResult {
        let nativeWrite = DYNativeTicket.hasTicket
        if !nativeWrite {
            guard await ensureWriteReady() else {
                DYLiveModel.log("DDACT digg 签名页没就绪")
                return .failed("点赞失败，请稍后重试")
            }
        }
        let args: [String: Any] = ["id": id, "type": like ? "1" : "0", "itemType": String(itemType)]
        func requestOnce() async throws -> DYDiggOutcome {
            let d = try await call(Self.diggJS, args: args, attempts: 1)
            let r = try JSONDecoder().decode(DYActionResp.self, from: d)
            return DYDiggEvaluator.evaluate(r)
        }

        var outcome = try await requestOnce()
        if case .needsRearm(let why) = outcome {
            guard !nativeWrite, await rearmWritePage() else { return .failed(why) }
            outcome = try await requestOnce()
        }
        if case .needsVerify(let decision) = outcome {
            DYLiveModel.log("DDACT digg verify-required id=\(id) like=\(like)")
            switch await DYPassportVerify.run(decision: decision) {
            case .passed:
                if nativeWrite { await DYCookieJar.shared.pullFromWebKit(tag: "digg") }
                outcome = try await requestOnce()
            case .cancelled:
                return .failed("已取消验证")
            case .failed(let why):
                return .failed("验证未完成：\(why)")
            }
        }
        switch outcome {
        case .ok: return .ok
        case .notLoggedIn: return .notLoggedIn
        case .needsVerify: return .failed("操作失败，请稍后再试")
        case .needsRearm(let why), .failed(let why): return .failed(why)
        }
    }

    /// 不感兴趣：网页版同一个接口（commit/dislike/item），抖音据此减少同类推荐
    func dislike(_ id: String) async throws -> DYActionResult {
        let d = try await call(Self.dislikeJS, args: ["id": id], attempts: 2)
        let r = try JSONDecoder().decode(DYActionResp.self, from: d)
        return Self.interpret(r)
    }

    /// 统一解读：status_code 8 = 用户未登录；0 = 成功
    private static func interpret(_ r: DYActionResp) -> DYActionResult {
        if r.status == 200, (r.statusCode ?? 0) == 0 { return .ok }
        if r.statusCode == 8 || (r.msg ?? "").contains("未登录") { return .notLoggedIn }
        return .failed(r.msg?.isEmpty == false ? r.msg! : "点赞失败（\(r.statusCode ?? r.status)）")
    }

    /// 真收藏 / 取消收藏
    func favorite(_ id: String, add: Bool) async throws -> DYActionResult {
        let d = try await call(Self.favJS, args: ["id": id, "action": add ? "1" : "0"])
        let r = try JSONDecoder().decode(DYActionResp.self, from: d)
        return Self.interpret(r)
    }


    /// 是否已登录（登录后推荐流才跟着账号走）
    func isLoggedIn() async -> Bool {
        // 原生开关：直接读共享 cookie 里的登录票据，不用等网页
        await DYNativeCookies.loggedIn()
    }

    /// insert：要「插到最前」的评论 cid（逗号分隔，一级评论在前、楼中楼在后）。网页从消息点评论跳视频就是这么定位的，
    /// 实测传楼中楼 cid 时会把它的一级评论顶到第一条，并把那条回复放进 reply_comment。
    func fetchComments(_ id: String, cursor: Int, insert: String? = nil) async throws -> (items: [DYComment], cursor: Int, hasMore: Bool, total: Int) {
        // 原生签名直连：不等签名页就绪；拿不到再走网页
        if DYNative.enabled, let p = await DYNative.comments(id, cursor: cursor, insert: insert) { return p }
        if DYNative.nativeOnly { throw DYError.bad("评论加载失败") }
        let d = try await call(Self.commentJS, args: ["id": id, "cursor": String(cursor), "ins": insert ?? ""])
        let p = try JSONDecoder().decode(DYCommentPage.self, from: d)
        guard p.status == 200 else { throw DYError.blocked("HTTP \(p.status)") }
        let withImg = p.items.filter { !($0.images ?? []).isEmpty }.count
        let withStk = p.items.filter { $0.sticker != nil }.count
        if withImg + withStk > 0 { DYLiveModel.log("DDCOMMENTIMG aweme=\(id) n=\(p.items.count) images=\(withImg) stickers=\(withStk)") }
        return (p.items, p.cursor, p.hasMore, p.total)
    }

    private var liveMaxTime = "0"
    private var liveOffset = 0
    private var liveCursorGeneration = UUID()

    /// 关注的主播里正在直播的。列表只带展示信息；播放地址等选中单个主播再解析。
    func fetchFollowLive() async throws -> [DYLiveRoom] {
        let result = await followLiveResult()
        switch result.kind {
        case .rooms:
            return result.items
        case .nobodyLive, .filtered:
            return []
        case .notLoggedIn:
            throw DYError.blocked("HTTP 401")
        case .decodeFailed, .unexpectedShape:
            throw DYError.bad("直播数据无法解析")
        case .requestFailed:
            throw DYError.blocked(result.status == 200 ? "连接失败" : "HTTP \(result.status)")
        }
    }

    /// 同一次关注直播请求的分类结果。空列表不会一律当成没人直播。
    /// `ignoreCache` 用于手动刷新。15 秒内的缓存只有主播信息，没有播放地址。
    func followLiveResult(ignoreCache: Bool = false) async -> DYFollowLiveResult {
        let generation = followSessionCache.generation
        if !ignoreCache, let cached = followSessionCache.cachedItems(now: Date()) {
            let rooms = DYFollowLiveIdentity.unique(cached.map { DYLiveRoom($0) }, id: \.id, webRid: \.webRid)
            DYLiveModel.log("DDFOLLOWLIVE outcome=rooms source=cache n=\(rooms.count) listRequests=0 detailRequests=0")
            return DYFollowLiveResult(kind: .rooms, items: rooms, status: 200, stats: nil, fromCache: true)
        }
        let joining = followSessionCache.beginList(generation: generation)
        let epoch = followSessionCache.listEpoch
        if joining, let followLiveTask {
            let result = await followLiveTask.value
            return scopedFollowResult(result, generation: generation, epoch: epoch)
        }
        followLiveTicket += 1
        let ticket = followLiveTicket
        let task = Task { await self.performFollowLive(generation: generation, epoch: epoch) }
        followLiveTask = task
        let result = await task.value
        if followLiveTicket == ticket {
            followLiveTask = nil
            followSessionCache.finishList(generation: generation)
        }
        return scopedFollowResult(result, generation: generation, epoch: epoch)
    }

    /// 只解析当前这一间。已有可播地址时不再请求。同一个 webRid、同一代际的进行中请求会合并。
    func resolveFollowRoom(webRid: String) async -> DYFollowLiveResult {
        let generation = followSessionCache.generation
        let epoch = followSessionCache.listEpoch
        let result: DYFollowLiveResult
        if followSessionCache.beginRoom(webRid: webRid), let current = followRoomTask, current.rid == webRid {
            result = await current.task.value
        } else {
            followRoomTicket += 1
            let ticket = followRoomTicket
            let task = Task { await self.performFollowRoom(webRid) }
            followRoomTask = (webRid, ticket, task)
            result = await task.value
            if followRoomTask?.ticket == ticket {
                followRoomTask = nil
                followSessionCache.finishRoom(webRid: webRid, generation: generation)
            }
        }
        if result.kind == .notLoggedIn {
            followSessionCache.noteNotLoggedIn(generation: generation, epoch: epoch)
        }
        return scopedFollowResult(result, generation: generation, epoch: epoch)
    }

    private var followLiveTask: Task<DYFollowLiveResult, Never>?
    private var followLiveTicket = 0
    private var followSessionCache = DYFollowSessionCache(ttl: 15)
    private var followRoomTask: (rid: String, ticket: Int, task: Task<DYFollowLiveResult, Never>)?
    private var followRoomTicket = 0

    private func scopedFollowResult(_ result: DYFollowLiveResult, generation: Int, epoch: Int) -> DYFollowLiveResult {
        if result.kind == .notLoggedIn, followSessionCache.generation == generation, followSessionCache.listEpoch == epoch {
            var visible = result
            visible.items = []
            visible.stale = false
            return visible
        }
        guard followSessionCache.accepts(generation: generation, epoch: epoch) else {
            var hidden = result
            hidden.items = []
            hidden.stale = true
            return hidden
        }
        return result
    }

    private func performFollowLive(generation: Int, epoch: Int) async -> DYFollowLiveResult {
        let started = ProcessInfo.processInfo.systemUptime
        let data: Data
        do { data = try await call(DYFollowLiveScripts.list, args: [:], attempts: 2) }
        catch {
            DYLiveModel.log("DDFOLLOWLIVE outcome=request_failed listRequests=1 detailRequests=0 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: .requestFailed, items: [], status: -1, stats: nil)
        }
        do {
            let page = try JSONDecoder().decode(DYFollowLivePayload.self, from: data)
            let items = DYFollowLiveIdentity.unique(page.items, id: \.id, webRid: \.webRid)
            let kind = DYFollowLiveClassify.kind(status: page.status, itemCount: items.count, stats: page.stats)
            let stats = page.stats
            if kind == .rooms, !items.isEmpty {
                followSessionCache.store(items: items.map(\.followMetadata), generation: generation, epoch: epoch, now: Date())
            } else if kind == .notLoggedIn {
                followSessionCache.noteNotLoggedIn(generation: generation, epoch: epoch)
            }
            DYLiveModel.log("DDFOLLOWLIVE outcome=\(kind.rawValue) status=\(page.status) http=\(stats?.http ?? -1) code=\(stats?.code.map(String.init) ?? "-") list=\(stats?.list ?? -1) kept=\(items.count) dropped=\(stats?.dropped ?? -1) listRequests=1 detailRequests=0 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: kind, items: kind == .rooms ? items : [], status: page.status, stats: stats)
        } catch {
            DYLiveModel.log("DDFOLLOWLIVE outcome=decode_failed listRequests=1 detailRequests=0 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: .decodeFailed, items: [], status: -1, stats: nil)
        }
    }

    private func performFollowRoom(_ webRid: String) async -> DYFollowLiveResult {
        let started = ProcessInfo.processInfo.systemUptime
        let data: Data
        do { data = try await call(DYFollowLiveScripts.room, args: ["rid": webRid], attempts: 1) }
        catch {
            DYLiveModel.log("DDFOLLOWROOM outcome=request_failed detailRequests=1 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: .requestFailed, items: [], status: -1, stats: nil)
        }
        do {
            let page = try JSONDecoder().decode(DYFollowLivePayload.self, from: data)
            let decoded = DYFollowLiveClassify.kind(status: page.status, itemCount: page.items.count, stats: page.stats)
            let playable = page.items.filter { !$0.liveStreams.isEmpty }
            let kind: DYFollowLiveKind = decoded == .rooms && playable.isEmpty ? .filtered : decoded
            DYLiveModel.log("DDFOLLOWROOM outcome=\(kind.rawValue) status=\(page.status) detailRequests=1 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: kind, items: kind == .rooms ? playable : [], status: page.status, stats: page.stats)
        } catch {
            DYLiveModel.log("DDFOLLOWROOM outcome=decode_failed detailRequests=1 elapsed=\(Self.elapsed(since: started))")
            return DYFollowLiveResult(kind: .decodeFailed, items: [], status: -1, stats: nil)
        }
    }

    private static func elapsed(since started: TimeInterval) -> String {
        String(format: "%.3f", ProcessInfo.processInfo.systemUptime - started)
    }

    func fetchLive(reset: Bool, zone: DYLiveZone? = nil) async throws -> [DYLiveRoom] {
        if reset { liveMaxTime = "0"; liveOffset = 0; liveCursorGeneration = UUID() }
        let generation = liveCursorGeneration
        if let zone {
            let d = try await callLive(Self.zoneJS, args: ["partition": zone.id, "ptype": zone.type, "offset": String(liveOffset)])
            guard liveCursorGeneration == generation else { return [] }
            let p = try JSONDecoder().decode(DYLiveResp.self, from: d)
            guard p.status == 200 else {
                throw DYError.bad("加载失败（\(p.status)）")
            }
            liveOffset += 15
            return p.items
        }
        let d = try await call(Self.liveJS, args: ["maxtime": liveMaxTime])
        guard liveCursorGeneration == generation else { return [] }
        let p = try JSONDecoder().decode(DYLiveResp.self, from: d)
        guard p.status == 200 else { throw DYError.blocked("HTTP \(p.status)") }
        liveMaxTime = String(Int(Date().timeIntervalSince1970))
        return p.items
    }

    // 直播专区（网页版 live.douyin.com/categorynew/4_103_1_<id> 同一接口）：一页 15 个，按 offset 翻页
    private static let zoneJS = #"""
    const P = { aid: '6383', app_name: 'douyin_web', live_id: '1', device_platform: 'web', language: 'zh-CN', enter_from: 'page_refresh',
      cookie_enabled: 'true', screen_width: '1440', screen_height: '900', browser_language: 'zh-CN', browser_platform: 'MacIntel',
      browser_name: 'Safari', browser_version: '26.0', os_name: 'Mac OS', os_version: '10.15.7',
      count: '15', offset: offset, partition: partition, partition_type: ptype, req_from: '2' };
    const r = await req('GET', 'https://live.douyin.com/webcast/web/partition/detail/room/v2/?' + new URLSearchParams(P).toString());
    const d = parse(r.t);
    const arr = d && d.data && Array.isArray(d.data.data) ? d.data.data : null;
    if (!arr) return JSON.stringify({ status: r.s === 200 ? 403 : r.s, items: [] });
    const items = arr.filter(it => it && it.room && it.room.stream_url).map(it => {
      const room = it.room, su = room.stream_url || {}, o = room.owner || {};
      return { id: String(room.id_str || room.id), webRid: String(it.web_rid || o.web_rid || ''), title: room.title || '',
        owner: o.nickname || '', avatar: first(o.avatar_thumb), cover: first(room.cover), ownerSec: o.sec_uid || null, ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 0,
        viewers: (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.stats && room.stats.user_count_str) || room.user_count_str || '',
        hls: su.hls_pull_url_map || {}, flv: compatibleLiveFLV(su), portrait: su.stream_orientation !== 2, def: su.default_resolution || null };
    }).filter(x => Object.keys(x.hls).length > 0 || Object.keys(x.flv).length > 0);
    return JSON.stringify({ status: r.s, items });
    """#

    // 直播推荐：live.douyin.com/webcast/feed/（跨子域 XHR 同样被页面 SDK 签名，实测 200 / 20 条）
    private static let liveJS = #"""
    const P = { aid: '6383', app_name: 'douyin_web', live_id: '1', device_platform: 'web', language: 'zh-CN', enter_from: 'link_share',
      cookie_enabled: 'true', screen_width: '1440', screen_height: '900', browser_language: 'zh-CN', browser_platform: 'MacIntel',
      browser_name: 'Safari', browser_version: '26.0', os_name: 'Mac OS', os_version: '10.15.7', channel: 'channel_pc_web',
      request_tag_from: 'web', need_map: '1', liveid: '1', is_draw: '1', inner_from_drawer: '0', custom_count: '20',
      action: 'load_more', action_type: 'loadmore', enter_source: 'web_homepage_hot_web_live_card',
      source_key: 'web_homepage_hot_web_live_card', is_ssr: 'true', maxtime: maxtime };
    const r = await req('GET', 'https://live.douyin.com/webcast/feed/?' + new URLSearchParams(P).toString());
    const d = parse(r.t);
    if (!d || !Array.isArray(d.data)) return JSON.stringify({ status: r.s === 200 ? 403 : r.s, items: [] });
    const items = d.data.filter(it => it && it.type === 1 && it.data && it.data.stream_url).map(it => {
      const room = it.data, su = room.stream_url || {}, o = room.owner || {};
      return { id: String(room.id_str || room.id), webRid: String(it.web_rid || o.web_rid || ''), title: room.title || '',
        owner: o.nickname || '', avatar: first(o.avatar_thumb), cover: first(room.cover), ownerSec: o.sec_uid || null, ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 0,
        viewers: (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.stats && room.stats.user_count_str) || room.user_count_str || '',
        hls: su.hls_pull_url_map || {}, flv: compatibleLiveFLV(su), portrait: su.stream_orientation !== 2, def: su.default_resolution || null };
    }).filter(x => Object.keys(x.hls).length > 0 || Object.keys(x.flv).length > 0);
    return JSON.stringify({ status: r.s, items });
    """#

    private static let diggJS = #"""
    const sdkOk = typeof sdkReady === 'function' ? await sdkReady(6000) : true;
    if (!sdkOk) {
      return JSON.stringify({ status: 403, statusCode: null, msg: '签名模块未就绪', hooked: false, verify: null, bdt: 0 });
    }
    const it = (typeof itemType === 'string' && itemType) ? itemType : '0';
    // 网页版同款：参数在表单里（只放 query、body 为空时会被人机验证 bdturing 拦下）
    const u = '/aweme/v1/web/commit/item/digg/?' + q({});
    const r = await req('POST', u, new URLSearchParams({ aweme_id: id, item_type: it, type: type }).toString());
    const raw = r.t || '';
    const d = parse(raw) || {};
    const statusCode = typeof d.status_code === 'number' ? d.status_code : null;
    const h = String(r.h || '');
    const vm = h.match(/\nx-tt-verify-passport-decision:\s*([^\r\n]*)/i);
    const verify = statusCode !== 0 && vm && vm[1].trim() ? vm[1].trim() : null;
    const bdt = statusCode !== 0 && /\nx-vc-bdturing-parameters:/i.test(h) ? 1 : 0;
    const empty200 = r.s === 200 && statusCode === null && !raw.trim();
    const fallback = empty200 ? '抖音返回空响应，点赞未确认生效' : (r.s === -10 ? '登录签名票据未就绪' : (r.s === 200 ? '' : raw.slice(0, 120)));
    return JSON.stringify({ status: r.s, statusCode, msg: d.status_msg || fallback, hooked: true, verify, bdt });
    """#

    private static let dislikeJS = #"""
    const r = await req('POST', '/aweme/v1/web/commit/dislike/item/?' + q({ aweme_id: id }),
      new URLSearchParams({ aweme_id: id }).toString());
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code, msg: d.status_msg || (r.s === 200 ? '' : (r.t || '').slice(0, 120)) });
    """#

    private static let favJS = #"""
    const P = Object.assign({}, base, { aweme_id: id, action: action });
    const tries = ['/aweme/v1/web/commit/item/collect/', '/aweme/v1/web/aweme/collect/'];
    let last = { status: -1 };
    for (const u of tries) {
      const r = await req('POST', u + '?' + new URLSearchParams(P).toString(), '');
      const d = parse(r.t) || {};
      if (r.s === 200 && (d.status_code === 0 || d.status_code === undefined)) return JSON.stringify({ status: 200, statusCode: 0 });
      last = { status: r.s, statusCode: d.status_code, msg: (d.status_msg || r.t.slice(0, 120)) };
    }
    return JSON.stringify(last);
    """#

    /// SDK 就绪后清空隐藏页：停媒体、清 body 与样式表，之后新增元素（脚本除外）也移除。
    /// 清空后签名请求照常（热搜、观看上报、作品列表都验证过）。
    private static let quietPageJS = #"""
    (() => { try {
      document.querySelectorAll('video,audio').forEach(v => { try { v.pause(); v.removeAttribute('src'); v.load(); } catch (e) {} });
      if (document.body) {
        document.body.replaceChildren();
        new MutationObserver(ms => ms.forEach(m => m.addedNodes.forEach(n => { if (n.nodeType === 1 && n.tagName !== 'SCRIPT' && n.tagName !== 'IFRAME') n.remove(); })))
          .observe(document.body, { childList: true });
      }
      document.querySelectorAll('style,link[rel=stylesheet]').forEach(e => e.remove());
      return 'quiet';
    } catch (e) { return 'err ' + e; } })()
    """#

    private static let loginJS = #"""
    return (document.cookie || '').includes('sessionid') ? 'sessionid' : '0';
    """#

    // 共用：在页面世界里发 XHR（被抖音 SDK hook，自动加签名）
    static let requestJS = #"""
    // FLV 自己拆包（DYLiveFLV），H.264 和 H.265 都能播；只去掉加密的线路
    const compatibleLiveFLV = su => {
      const raw = su.live_core_sdk_data && su.live_core_sdk_data.pull_data && su.live_core_sdk_data.pull_data.stream_data;
      const sdk = typeof raw === 'string' ? parse(raw) : raw;
      const locked = new Set();
      for (const group of Object.values((sdk && sdk.data) || {}))
        for (const stream of Object.values(group || {})) if (stream && stream.flv && stream.enableEncryption) locked.add(stream.flv);
      return Object.fromEntries(Object.entries(su.flv_pull_url || {}).filter(([_, u]) => u && !locked.has(u)));
    };
    const req = (method, path, body, headers = {}) => new Promise(ok => {
      const x = new XMLHttpRequest();
      let done = false;
      const fin = r => { if (!done) { done = true; ok(r) } };
      x.timeout = 12000;
      x.ontimeout = () => fin({ s: -2, t: '' });
      // 硬超时：页面安全 SDK 会接管 XHR，部分接口它压着不放、x.timeout 也不触发 → Promise 永远挂死
      setTimeout(() => { try { x.abort() } catch (e) {} fin({ s: -3, t: '' }) }, 14000);
      x.open(method, path); x.withCredentials = true;
      const extraHeaders = Object.entries(headers || {});
      const hasHeader = name => extraHeaders.some(([key]) => key.toLowerCase() === name);
      if (!hasHeader('accept')) x.setRequestHeader('Accept', 'application/json, text/plain, */*');
      if (method === 'POST' && !hasHeader('content-type')) x.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded; charset=UTF-8');
      for (const [name, value] of extraHeaders) x.setRequestHeader(name, String(value));
      x.onload = () => { let h = ''; try { h = '\n' + (x.getAllResponseHeaders() || ''); } catch (e) {} fin({ s: x.status, t: x.responseText, u: String(x.responseURL || ''), h }); }; x.onerror = () => fin({ s: -1, t: '' });
      x.send(body || null);
    });
    const base = { device_platform: 'webapp', aid: '6383', channel: 'channel_pc_web', pc_client_type: '1', pc_libra_divert: 'Mac',
      update_version_code: '170400', support_h265: '1', support_dash: '0', version_code: '170400', version_name: '17.4.0',
      cookie_enabled: 'true', screen_width: '1440', screen_height: '900', browser_language: 'zh-CN', browser_platform: 'MacIntel',
      browser_name: 'Safari', browser_version: '26.0', browser_online: 'true', engine_name: 'WebKit', engine_version: '605.1.15',
      os_name: 'Mac OS', os_version: '10.15.7', cpu_core_num: '8', device_memory: '8', platform: 'PC', downlink: '10',
      effective_type: '4g', round_trip_time: '50' };
    const parse = t => { try { return JSON.parse(t) } catch (e) { return null } };
    // 抖音安全 SDK 在 load 之后还要一会儿才接管 XHR；没接管就发写请求会不带 a_bogus 签名，
    // 服务端直接丢弃（200 空 body 或 403），而读接口不受影响。写接口一律先等它就绪。
    const sdkReady = async (ms) => {
      const t0 = Date.now();
      while (Date.now() - t0 < (ms || 6000)) {
        let hooked = false;
        try { hooked = !/native code/.test(XMLHttpRequest.prototype.send.toString()) && !/native code/.test(window.fetch.toString()) } catch (e) {}
        if (typeof window.byted_acrawler !== 'undefined' && hooked) return true;
        await new Promise(r => setTimeout(r, 150));
      }
      return false;
    };
    const first = o => (o && o.url_list && o.url_list[0]) || null;
    const q = s => new URLSearchParams(Object.assign({}, base, s)).toString();
    // 只去掉 os_name 就有作品；主页资料等接口不受影响）→ 主页作品一直「这里还没有内容」
    const qPost = s => { const o = Object.assign({}, base, s); delete o.os_name; return new URLSearchParams(o).toString(); };
    // 直连 CDN（douyinvod）优先：实测首字节 0.27–0.30s；www.douyin.com/aweme/v1/play/ 多跳一次 0.95–1.85s
    const pickPlay = l => (l || []).find(u => !u.includes('/aweme/v1/play/')) || (l && l[0]) || null;
    const pickRedirect = l => (l || []).find(u => u.includes('/aweme/v1/play/')) || null;
    // 清晰度：按「有效码率」挑最高一档（H.265 同码率约等于 H.264 的 1.4 倍），跳过弱网档
    const resOf = r => {
      const pa = r.play_addr || {}, w = pa.width || 0, h = pa.height || 0;
      if (w && h) return Math.min(w, h);
      // 档名两种：normal_540_0（分辨率在中间）/ 540_3_1、1080_1_1（分辨率在开头，多为 H.265）
      const m = /(?:^|_)(\d{3,4})_/.exec(r.gear_name || ''); return m ? +m[1] : 0;
    };
    // format=dash 的档只有画面没有声音（音轨单独给），只能用 format=mp4 的
    // 档名末位 _2 = 字节自研 ByteVC2（文件里是 bvc2），iPhone 解不了 → 有声没画面。
    // 普通视频的 H.265 档末位是 _1（hvc1，能解）。播放地址只从能解的档里挑。
    const decodable = r => !/_2$/.test(r.gear_name || '');
    const withAudio = r => (!r.format || r.format === 'mp4') && decodable(r);
    // 弱网档：档名带 adapt_lowest / lower 且不超过 1080p。
    // 2K / 4K 档也叫 adapt_lowest_1440_1、adapt_lowest_4_1、…_adapt_lower_4_1（H.265，码率不低），不能按名字一起丢掉
    const weakGear = r => /adapt_lowest|lower/i.test(r.gear_name || '') && resOf(r) <= 1080;
    const bestRate = v => {
      const rs = (v.bit_rate || []).filter(r => r && withAudio(r) && r.play_addr && r.play_addr.url_list && r.play_addr.url_list.length)
        .filter(r => !weakGear(r));
      rs.sort((a, b) => ((b.bit_rate || 0) * (b.is_h265 ? 1.4 : 1)) - ((a.bit_rate || 0) * (a.is_h265 ? 1.4 : 1)));
      return rs[0] || null;
    };
    const fastRate = v => {
      const rs = (v.bit_rate || []).filter(r => r && withAudio(r) && r.play_addr && r.play_addr.url_list && r.play_addr.url_list.length && resOf(r) >= 540);
      rs.sort((a, b) => (a.bit_rate || 0) - (b.bit_rate || 0));
      return rs[0] || null;
    };
    // 省流量档：≥540p、非弱网档里码率最低的（H.265 优先，同画质约省一半）
    const saverRate = v => {
      const rs = (v.bit_rate || []).filter(r => r && withAudio(r) && r.play_addr && r.play_addr.url_list && r.play_addr.url_list.length
        && resOf(r) >= 540 && !/adapt_lowest|lower/i.test(r.gear_name || ''));
      rs.sort((a, b) => (a.bit_rate || 0) - (b.bit_rate || 0));
      return rs[0] || null;
    };
    const gearList = v => {
      const best = {};
      for (const r of (v.bit_rate || [])) {
        if (!r || !withAudio(r) || !r.play_addr || !r.play_addr.url_list || !r.play_addr.url_list.length) continue;
        if (weakGear(r)) continue;
        const res = resOf(r);
        if (!res) continue;
        const score = (r.bit_rate || 0) * (r.is_h265 ? 1.4 : 1);
        if (!best[res] || score > best[res].score) best[res] = { score, url: pickRedirect(r.play_addr.url_list) || pickPlay(r.play_addr.url_list) };
      }
      return Object.keys(best).map(k => ({ res: +k, url: best[k].url })).filter(g => g.url).sort((x, y) => y.res - x.res);
    };
    // 抖音作品 → 精简结构（推荐 / 关注 / 搜索 / 喜欢 / 收藏 / 历史 / 作品 共用）
    // 图文的背景音乐：音乐播放地址优先；部分作品的 play_url 是空的（授权曲目常见），
    // 这时作品自带的视频地址就是一条纯音频音轨，直接拿来当背景音乐。
    const audioURL = o => {
      if (!o) return null;
      const list = Array.isArray(o.url_list) ? o.url_list : [];
      const u = list.find(x => typeof x === 'string' && /^https?:\/\//.test(x));
      if (u) return u;
      return (typeof o.uri === 'string' && /^https?:\/\//.test(o.uri)) ? o.uri : null;
    };
    const galleryMusic = a => {
      const m = audioURL(a && a.music && a.music.play_url);
      if (m) return m;
      if (!(a && a.images && a.images.length)) return null;
      return audioURL(a && a.video && a.video.play_addr);
    };
    // 实况照片：images[i].video 是那张照片配的几秒短视频。与 images 逐张对齐（没有视频的给空串），全无则返回 null
    const liveVideoList = a => {
      const out = [];
      for (const i of (a.images || [])) {
        if (!first(i)) continue;
        const pa = i.video && (i.video.play_addr || i.video.play_addr_h264);
        const l = (pa && pa.url_list) || [];
        out.push(pickRedirect(l) || pickPlay(l) || '');
      }
      return out.some(Boolean) ? out : null;
    };
    const mapA = a => {
      const v = a.video || {}, urls = (v.play_addr && v.play_addr.url_list) || [];
      const st = a.statistics || {};
      const allURLs = [...urls, ...((v.bit_rate || []).filter(withAudio).flatMap(r => (r.play_addr && r.play_addr.url_list) || []))];
      const def = pickPlay(urls), br = bestRate(v), best = br ? pickPlay(br.play_addr.url_list) : null;
      // 最优档没有重定向地址时，退而求其次找任意一档的重定向地址（直连 CDN 现在 403，不能用来起播）
      const anyRedirect = pickRedirect(br ? br.play_addr.url_list : urls) || pickRedirect(allURLs);
      const fr = fastRate(v), fast = fr ? pickPlay(fr.play_addr.url_list) : null;
      const pd = v.play_addr || {};
      return {
        id: String(a.aweme_id), desc: a.desc || '',
        hashtagNames: [...new Set([...(a.text_extra || []).map(t => t.hashtag_name), ...(a.cha_list || []).map(t => t.cha_name)].filter(t => typeof t === 'string' && t.trim()))], width: v.width || 0, height: v.height || 0, duration: (v.duration || 0) / 1000,
        // ⚠️ 播放优先用重定向地址 /aweme/v1/play/：直连 CDN(douyinvod) 现在一律 403
        //（2026-11 实测新拉的数据也是 403），拿它起播会一直等到 AVPlayer 超时（10–30 秒黑屏）。
        // play = 重定向（能播、稳定）；playAlt = 直连 CDN（仅作兜底，下载仍优先用它快速重定向都行）
        play: anyRedirect || best || def,
        playAlt: best || def,
        playFast: fast && fast !== (best || def) ? fast : null,
        playSaver: (() => { const r = saverRate(v); return r ? (pickRedirect(r.play_addr.url_list) || pickPlay(r.play_addr.url_list)) : null; })(),
        gears: gearList(v),
        q: (br ? (br.gear_name || '?') + ' ' + resOf(br) + 'p h265=' + (br.is_h265 ? 1 : 0) + ' ' + Math.round((br.bit_rate || 0) / 1000) + 'k' : 'nolist')
          + ' | def ' + (pd.width || 0) + 'x' + (pd.height || 0) + ' | gears ' + (v.bit_rate || []).map(r => (r.gear_name || '?') + ':' + Math.round((r.bit_rate || 0) / 1000) + 'k' + (r.is_h265 ? 'h' : '')).join(','),
        // origin_cover = 原比例首帧（竖屏就是竖的）；cover 是网页推荐用的 4:3 横版裁切，会让竖屏视频先显示成横的
        cover: (a.__ddSelfList ? (first(v.cover) || first(v.origin_cover)) : (first(v.origin_cover) || first(v.cover)))
          || (a.images && a.images[0] && first(a.images[0])) || null,
        poster: first(v.cover) || null,
        images: (a.images || []).map(i => first(i)).filter(Boolean),
        liveVideos: liveVideoList(a),
        author: { name: (a.author && a.author.nickname) || '', avatar: a.author && first(a.author.avatar_thumb), secUid: a.author && a.author.sec_uid, uid: a.author && a.author.uid ? String(a.author.uid) : null, follow: a.author ? (a.author.follow_status || 0) : 0 },
        awemeType: a.aweme_type || 0,
        isTop: (a.is_top === true || Number(a.is_top) === 1) ? 1 : 0,
        publishedAt: typeof a.create_time === 'number' && Number.isFinite(a.create_time) && a.create_time > 0 ? a.create_time : null,
        publicationCityCode: typeof a.city === 'string' ? a.city : Number.isSafeInteger(a.city) ? String(a.city) : null,
        publicationCountry: a.region == null ? null : typeof a.region === 'string' ? a.region : '?',
        aiDeclaration: a.risk_infos && typeof a.risk_infos.content === 'string' && /(?:\bAI\b|人工智能)/i.test(a.risk_infos.content) ? (a.risk_infos.content.trim() || null) : null,
        stats: { digg: st.digg_count || 0, comment: st.comment_count || 0, collect: st.collect_count || 0, share: st.share_count || 0, play: st.play_count == null ? null : Number(st.play_count) },
        music: (a.music && a.music.title) || '',
        musicURL: galleryMusic(a),
        musicID: (a.music && (a.music.id_str || (a.music.id != null ? String(a.music.id) : ''))) || null,
        mixID: (a.mix_info && a.mix_info.mix_id) ? String(a.mix_info.mix_id) : null,
        mixName: (a.mix_info && a.mix_info.mix_name) || null,
        userDigged: a.user_digged ? 1 : 0,
        isCollect: (a.is_collect || a.is_collected || (a.collect_stat === 1)) ? 1 : 0,
        product: mapProduct(a)
      };
    };
    // 小黄车：anchor_info.extra 是 JSON 字符串数组，商品项带 product_id + product_detail_schema（ecom.douyin.com 详情页）。
    // anchor_info 也用于地点/游戏/小程序等挂件，只认带商品详情页的那种。
    function mapProduct(a) {
      try {
        const ai = a && a.anchor_info;
        if (!ai || typeof ai.extra !== 'string') return null;
        const list = JSON.parse(ai.extra);
        const p = (Array.isArray(list) ? list : [list]).find(x => x && x.product_id && /^https:\/\/[a-z0-9.-]*(douyin|jinritemai)\.com\//.test(x.product_detail_schema || x.jump_schema || ''));
        if (!p) return null;
        const img = p.elastic_images && p.elastic_images[0] && ((p.elastic_images[0].url_list || [])[0] || p.elastic_images[0].uri);
        return { id: String(p.product_id), promotionId: p.promotion_id ? String(p.promotion_id) : null, title: p.title || p.elastic_title || '商品',
          image: img || null, sales: typeof p.sales === 'number' ? p.sales : null,
          detailURL: p.product_detail_schema || p.jump_schema };
      } catch (e) { return null; }
    }
    """#

    /// 推荐流：网页版首页「推荐」竖屏流（tab/feed）。
    /// 不用 module/feed（module_id=3003101）：那是网页「精选」，横屏长视频多、偏大众，跟 App 推荐差很远。
    private static let tabFeedJS = #"""
    const P = Object.assign({}, base, { count: '10', refresh_index: refresh, video_type_select: '1',
      aweme_pc_rec_raw_data: JSON.stringify({ is_client: false, ff_danmaku_status: 0, danmaku_switch_status: 0 }),
      globalwid: '', pull_type: pull, min_window: '0', free_right: '0', ug_source: '', creative_id: '' });
    const r = await req('GET', '/aweme/v1/web/tab/feed/?' + new URLSearchParams(P).toString());
    const d = parse(r.t);
    if (!d) return JSON.stringify({ status: r.s, items: [], hasMore: false, msg: (r.t || '').replace(/[^\u4e00-\u9fa5A-Za-z0-9 ]/g, '').slice(-20),
      diag: 'tab s=' + r.s + ' signed=' + /a_bogus=/.test(r.u || '') + ' len=' + (r.t || '').length });
    const raw = d.aweme_list || [];
    // 推荐里的直播卡片（cell_room.rawdata 是直播间 JSON）：能拿到拉流地址的才留，按原位置插在视频之间
    const mapLiveCard = a => {
      const rd = a.cell_room && (typeof a.cell_room.rawdata === 'string' ? parse(a.cell_room.rawdata) : a.cell_room.rawdata);
      if (!rd || rd.status !== 2 || !rd.stream_url) return null;
      const su = rd.stream_url, o = rd.owner || {};
      const hls = Object.assign({}, su.hls_pull_url_map || {});
      if (!Object.keys(hls).length && su.hls_pull_url) hls[su.default_resolution || 'HD1'] = su.hls_pull_url;
      const flv = compatibleLiveFLV(su);
      if (!Object.keys(hls).length && !Object.keys(flv).length) return null;
      const portrait = su.stream_orientation !== 2;
      const cover = first(rd.cover) || first(o.avatar_large) || null;
      const viewers = (rd.user_count ? String(rd.user_count) : '') || (rd.stats && rd.stats.user_count ? String(rd.stats.user_count) : '') || (rd.stats && rd.stats.user_count_str) || rd.user_count_str || '';
      // 标题：直播间标题为空 / 只是「xx正在直播」时，用卡片自带的文案（a.desc），再不行用「主播名 正在直播」
      const generic = !rd.title || /正在直播$/.test(rd.title);
      const liveTitle = (generic && a.desc) ? a.desc : (rd.title || a.desc || ((o.nickname || '') + ' 正在直播'));
      return { id: 'live_' + String(rd.id_str || rd.id), desc: liveTitle, width: portrait ? 1080 : 1920, height: portrait ? 1920 : 1080, duration: 0,
        play: null, cover, images: [],
        author: { name: o.nickname || '', avatar: first(o.avatar_thumb), secUid: o.sec_uid || null, uid: o.id_str || (o.id ? String(o.id) : null), follow: (o.follow_info && o.follow_info.follow_status) || 0 },
        stats: { digg: 0, comment: 0, collect: 0, share: 0 }, music: '', userDigged: 0, isCollect: 0, awemeType: 101,
        live: { roomID: String(rd.id_str || rd.id), webRid: String(o.web_rid || rd.web_rid || (a.cell_room && a.cell_room.web_rid) || ''), title: liveTitle,
          owner: o.nickname || '', avatar: first(o.avatar_thumb), cover, viewers, hls, flv, portrait, def: su.default_resolution || null, ownerSec: o.sec_uid || null, ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 0 } };
    };
    // 广告不再丢：带 isAd 标记交给原生侧，设置里关了「推荐里显示广告」再过滤（以前 a.is_ads / raw_ad_data 直接丢）
    const items = raw.map(a => !a ? null : (a.cell_room ? mapLiveCard(a) : (a.video ? Object.assign(mapA(a), (a.is_ads || a.raw_ad_data) ? { isAd: true } : {}) : null))).filter(Boolean);
    const tall = raw.filter(a => a && a.video && a.video.height > a.video.width * 1.05).length;
    const fol = raw.filter(a => a && a.author && a.author.follow_status).length;
    // 推荐流成分统计（只读、不改过滤）：被丢的按原因分；保留的里标出带商品 / 直播中 / 软广的。
    // 字段名以网页接口实际为准，未知字段一并按 key 名收集，便于第一次拿到真实样本。
    const mix = { ad: 0, live: 0, noVideo: 0, other: 0, shop: 0, liveAuthor: 0, softAd: 0, keys: {} };
    const hasAny = (o, ks) => ks.some(k => o && o[k] != null && o[k] !== 0 && o[k] !== '' && !(Array.isArray(o[k]) && !o[k].length));
    for (const a of raw) {
      if (!a) continue;
      const isAd = !!(a.is_ads || a.raw_ad_data || a.ad_info);
      const isLive = !!(a.cell_room || a.room_id || (a.aweme_type === 101) || a.live_reason || a.web_rawdata && /room/.test(a.web_rawdata));
      const kept = a.video && !a.is_ads && !a.raw_ad_data;   // 统计口径不变：ad= 仍是广告条数
      if (!kept) {
        if (isAd) mix.ad++; else if (isLive) mix.live++; else if (!a.video) mix.noVideo++; else mix.other++;
        if (!a.video) for (const k of Object.keys(a)) if (/room|live|ad|ecom|shop|product|cell/i.test(k)) mix.keys['drop.' + k] = 1;
        if (isLive && !mix.liveSample) mix.liveSample = JSON.stringify({ t: a.aweme_type, id: a.aweme_id, cell_room: a.cell_room, live_sort_info: a.live_sort_info }).slice(0, 4000);
        continue;
      }
      if (hasAny(a, ['anchor_info', 'product_info', 'products_info', 'commerce_info', 'shop_info', 'promotions', 'simple_promotions', 'ecom_info', 'commodity_info'])
          || (a.commerce_info && (a.commerce_info.head_image_num || a.commerce_info.ad_source || a.commerce_info.ad_auction_type))) mix.shop++;
      if (a.author && (a.author.room_id || a.author.live_status === 1 || a.author.room_data)) mix.liveAuthor++;
      if (a.anchor_info && !mapProduct(a) && (mix.anchorSamples || 0) < 2) { mix.anchorSamples = (mix.anchorSamples || 0) + 1; mix.anchorSample = (mix.anchorSample || '') + ' ## ' + JSON.stringify({ type: a.anchor_info.type, title: a.anchor_info.title, extra: String(a.anchor_info.extra || '').slice(0, 700), sp: a.simple_promotions ? String(a.simple_promotions).slice(0, 500) : null }); }
      if (a.simple_promotions && (mix.spSamples || 0) < 1) { mix.spSamples = 1; mix.anchorSample = (mix.anchorSample || '') + ' ## SP ' + String(typeof a.simple_promotions === 'string' ? a.simple_promotions : JSON.stringify(a.simple_promotions)).slice(0, 1500); }
      if (a.is_ads === false && (a.ad_aweme_source || (a.commerce_config_data && a.commerce_config_data.length))) mix.softAd++;
      for (const k of Object.keys(a)) if (/anchor|product|promotion|commerce|ecom|shop|goods|commodity|cart|room/i.test(k)) mix.keys[k] = (mix.keys[k] || 0) + 1;
    }
    const mixLine = 'ad=' + mix.ad + ' live=' + mix.live + ' noVideo=' + mix.noVideo + ' other=' + mix.other +
      ' | kept shop=' + mix.shop + ' liveAuthor=' + mix.liveAuthor + ' softAd=' + mix.softAd +
      ' | keys=' + Object.keys(mix.keys).sort().join(',') + (mix.liveSample ? ' | LIVESAMPLE ' + mix.liveSample : '') + (mix.anchorSample ? ' | ANCHOR' + mix.anchorSample : '');
    return JSON.stringify({ status: r.s, items, hasMore: !!d.has_more, msg: d.status_msg || null, mix: mixLine,
      diag: 'tab s=' + r.s + ' code=' + d.status_code + ' signed=' + /a_bogus=/.test(r.u || '') + ' raw=' + raw.length + ' kept=' + items.length + ' tall=' + tall + ' follow=' + fol });
    """#

    private static let watchJS = #"""
    const s = await req('POST', '/aweme/v2/web/aweme/stats/?' + q({}),
      new URLSearchParams({ aweme_type: type, item_id: id, source: '0', play_delta: '1' }).toString());
    const ds = parse(s.t) || {};
    let h = { s: 0 }, dh = {};
    if (author) {
      h = await req('POST', '/aweme/v1/web/history/write/?' + q({}),
        new URLSearchParams({ aweme_id: id, author_id: author, pre_item_seen: seen, pre_item_id: pre }).toString());
      dh = parse(h.t) || {};
    }
    return JSON.stringify({ stats: [s.s, ds.status_code], history: [h.s, dh.status_code] });
    """#

    private static let commentJS = #"""
    const P = Object.assign({}, base, { aweme_id: id, cursor: cursor, count: '20', item_type: '0', whale_cut_token: '', cut_version: '1', rcFT: '' });
    if (ins) P.insert_ids = ins;
    const r = await req('GET', '/aweme/v1/web/comment/list/?' + new URLSearchParams(P).toString());
    const d = parse(r.t);
    if (!d) return JSON.stringify({ status: r.s, items: [], cursor: 0, hasMore: false, total: 0, msg: 'blocked' });
    const ddImg = o => { const u = o && o.url_list && o.url_list[0]; return u ? { u, w: o.width || 0, h: o.height || 0 } : null; };
    const ddImages = c => (c.image_list || []).map(x => {
      const m = ddImg(x.medium_url) || ddImg(x.thumb_url) || ddImg(x.crop_url) || ddImg(x.origin_url);
      const o = ddImg(x.origin_url) || m;
      return m ? { thumb: m.u, full: o.u, w: o.w || m.w, h: o.h || m.h } : null;
    }).filter(Boolean);
    const ddSticker = c => {
      const s = c.sticker; if (!s) return null;
      const st = ddImg(s.static_url) || ddImg(s.animate_url); if (!st) return null;
      const an = ddImg(s.animate_url) || st;
      return { thumb: st.u, full: an.u, w: s.width || st.w, h: s.height || st.h };
    };
    const ddStableID = v => typeof v === 'string' ? (v && v !== '0' ? v : null) : Number.isSafeInteger(v) && v > 0 ? String(v) : null;
    const ddCommentID = c => [c.cid, c.user && c.user.uid, c.reply_id, c.reply_to_reply_id].some(v => typeof v === 'number' && !Number.isSafeInteger(v)) ? '' : ddStableID(c.cid) || '';
    const one = c => ({
      id: ddCommentID(c), text: c.text || '', name: (c.user && c.user.nickname) || '', sec: (c.user && c.user.sec_uid) || null, avatar: c.user && first(c.user.avatar_thumb),
      digg: c.digg_count || 0, time: c.create_time || 0, replies: c.reply_comment_total || 0, ip: c.ip_label || null, userDigged: c.user_digged ? 1 : 0,
      images: ddImages(c), sticker: ddSticker(c),
      parent: ddStableID(c.reply_id),
      uid: ddStableID(c.user && c.user.uid),
      replyTo: ddStableID(c.reply_to_reply_id),
      replyToName: c.reply_to_username || null
    });
    // insert_ids 定位楼中楼时，那条回复挂在一级评论的 reply_comment 里
    const items = (d.comments || []).map(c => Object.assign(one(c), (ins && c.reply_comment && c.reply_comment.length) ? { pinned: c.reply_comment.map(r => Object.assign(one(r), { replies: 0 })) } : {}));
    return JSON.stringify({ status: r.s, items, cursor: d.cursor || 0, hasMore: !!d.has_more, total: d.total || 0, msg: null });
    """#
}
