// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation
import WebKit

/// 直播间里的实时消息和发言。
///
/// 后台开一个看不见的官方直播间网页，由它自己连弹幕服务器，这里只截它收到的数据来解。
/// 发言、点赞也交给它的官方入口：直接调接口会让抖音作废登录。
@MainActor
@Observable
public final class LiveChat {
    public struct Badge: Hashable, Sendable {
        public let url: URL
        /// 宽除以高
        public let aspect: Double
    }

    public struct Message: Identifiable, Equatable, Sendable {
        public enum Kind: Sendable { case chat, sticker, gift, notice }
        public let id: String
        public let kind: Kind
        public let name: String
        public let text: String
        public let image: URL?
        public let count: Int
        /// 等级、粉丝团这些小牌子，抖音下发的就是图
        public let badges: [Badge]

        init(_ e: DYLiveIMEvent) {
            id = e.id
            kind = switch e.kind { case .chat: .chat; case .emoji: .sticker; case .gift: .gift; default: .notice }
            name = e.user
            text = e.text
            image = e.image.flatMap(URL.init(string:))
            count = e.count
            badges = e.badges.prefix(2).compactMap { b in URL(string: b.url).map { Badge(url: $0, aspect: b.aspect) } }
        }
    }

    public enum Speaking: Equatable, Sendable { case loading, ready, needsLogin, unavailable(String) }

    public private(set) var messages: [Message] = []
    /// 谁来了、谁点了赞：只留最新一条，不进列表
    public private(set) var passing: Message?
    public private(set) var online: Int?
    public private(set) var likes: Int?
    /// 排在最前面的三位观众的头像
    public private(set) var viewers: [URL] = []
    public private(set) var speaking: Speaking = .loading
    public private(set) var hasEnded = false
    private(set) var track: DanmakuTrack?

    @ObservationIgnored private let page: DYHiddenPage
    @ObservationIgnored private let tap = Tap()
    @ObservationIgnored private var room: LiveRoom?
    @ObservationIgnored private var visit = UUID()
    @ObservationIgnored private var list: [DYLiveIMEvent] = []
    @ObservationIgnored private var pending: [DYLiveIMEvent] = []
    @ObservationIgnored private var stats = DYLiveRoomStats()
    @ObservationIgnored private var flush: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    /// 截到原始数据之后就不再读页面文字，免得同一条出两遍
    @ObservationIgnored private var hasRaw = false
    @ObservationIgnored private var lineNumber = 0
    @ObservationIgnored private var taps = 0
    @ObservationIgnored private var liking: Task<Void, Never>?

    public init() {
        page = DYHiddenPage(tag: "live", idleSeconds: 2)
        page.configure = { [tap] cfg in
            cfg.userContentController.addUserScript(WKUserScript(source: DYLiveScripts.hook, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            cfg.userContentController.add(tap, name: "ddLiveIM")
            Self.lean?.apply(cfg.userContentController)
        }
        tap.receive = { [weak self] kind, data in self?.receive(kind, data) }
        Lean.compile { Self.lean = $0 }
    }

    // MARK: 进出

    public func open(_ room: LiveRoom) {
        guard self.room?.id != room.id, !room.webRid.isEmpty, let url = URL(string: "https://live.douyin.com/\(room.webRid)") else { return }
        self.room = room
        visit = UUID()
        track = DanmakuTrack(live: room)
        messages = []; list = []; pending = []; stats = .init()
        passing = nil; online = nil; likes = nil; viewers = []
        speaking = .loading
        hasEnded = false
        hasRaw = false
        _ = page.open(url)
        polling?.cancel()
        polling = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                // 输入框好了以后只是偶尔看看有没有被禁言
                try? await Task.sleep(for: .seconds(self?.speaking == .ready && self?.hasRaw == true ? 5 : 1))
                guard !Task.isCancelled, let self else { return }
                await self.poll(beats)
                beats += 1
            }
        }
    }

    public func close() {
        room = nil
        visit = UUID()
        polling?.cancel()
        flush?.cancel(); flush = nil
        liking?.cancel(); liking = nil
        taps = 0
        track = nil
        page.close()
    }

    /// 刚登录完，让网页也换成登录后的样子
    public func reload() {
        speaking = .loading
        page.web?.reload()
    }

    // MARK: 收

    private func receive(_ kind: String, _ raw: Data) {
        let visit = visit
        // 热门直播间一秒几十条，解压和解析放后台
        Task.detached(priority: .userInitiated) { [weak self] in
            let r = DYLiveIM.events(fromFrame: raw, kind: kind)
            await self?.take(r.events, r.stats, visit)
        }
    }

    private func take(_ events: [DYLiveIMEvent], _ s: DYLiveRoomStats, _ from: UUID) {
        guard from == visit, room != nil else { return }
        stats.apply(s)
        if !events.isEmpty, !hasRaw { hasRaw = true; DYLiveModel.log("DDLIVEIM active n=\(events.count)") }
        pending += events
        // 攒四分之一秒再交给界面
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.flush = nil
            self.deliver()
        }
    }

    private func deliver() {
        let events = pending
        pending = []
        if let v = stats.online, v != online { online = v }
        if let v = stats.likeTotal, v != likes { likes = v }
        if let v = stats.topViewers?.compactMap(URL.init(string:)), v != viewers { viewers = v }
        guard !events.isEmpty else { return }
        if events.contains(where: { $0.kind == .ended }) { hasEnded = true }
        let (fresh, last) = DYLiveIM.split(events)
        if let last { passing = Message(last) }
        guard !fresh.isEmpty else { return }
        list = DYLiveIM.merge(list, fresh)
        messages = list.map(Message.init)
        let lines = fresh.filter { $0.kind == .chat }.map { (id: $0.id, text: $0.text) }
        if !lines.isEmpty { track?.push(lines) }
    }

    private func poll(_ beat: Int) async {
        guard let web = page.web else { return }
        let visit = visit
        guard let r = try? await web.evaluateJavaScript("({items: \(DYLiveScripts.lines), state: \(DYLiveScripts.composer)})") as? [String: Any],
              visit == self.visit else { return }
        let state = r["state"] as? [String: Any] ?? [:]
        #if DEBUG
        if beat % 5 == 1 {
            let d = try? await web.evaluateJavaScript("[location.href, document.title, document.readyState, !!window.__ddImHook, (document.body && document.body.innerText || '').replace(/\\s+/g, ' ').slice(0, 200)].join(' | ')")
            DYLiveModel.log("DDCHAT beat=\(beat) raw=\(hasRaw) \(d ?? "-")")
        }
        #endif
        let now: Speaking = if state["ready"] as? Bool == true { .ready }
            else if state["wall"] as? String == "login" { .needsLogin }
            else if let note = state["note"] as? String { .unavailable(note) }
            else { .loading }
        if now != speaking { speaking = now; DYLiveModel.log("DDCHAT composer=\(now)") }
        guard !hasRaw, beat > 5, let rows = r["items"] as? [[String]] else { return }
        let lines = rows.filter { $0.count == 2 }.map { row -> DYLiveIMEvent in
            lineNumber += 1
            return DYLiveIMEvent(id: "dom:\(lineNumber)", kind: .chat, user: row[0], text: row[1])
        }
        guard !lines.isEmpty else { return }
        pending += lines
        deliver()
    }

    // MARK: 发

    /// 只有平台明确收下才算成功；没等到确认时如实说，不自动重发
    public func send(_ text: String) async throws {
        guard AweClient.shared.session == .signedIn else { throw AweError.needsLogin }
        switch speaking {
        case .needsLogin: throw AweError.needsLogin
        case .unavailable(let why): throw AweError.failed(why)
        case .loading: throw AweError.failed("正在连接，请稍后再发")
        case .ready: break
        }
        guard let web = page.web else { throw AweError.failed("正在连接，请稍后再发") }
        let visit = visit
        let raw = try? await web.callAsyncJavaScript(DYLiveScripts.send, arguments: ["text": text], contentWorld: .page) as? String
        guard visit == self.visit else { return }
        guard let raw, let r = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any], let state = r["state"] as? String else {
            throw AweError.failed("可能已发送，请查看聊天")
        }
        DYLiveModel.log("DDSEND live state=\(state) code=\(r["code"] ?? "-") hint=\(r["hint"] ?? "-")")
        if state != "sent" { throw AweError.failed(r["message"] as? String ?? "可能已发送，请查看聊天") }
    }

    /// 双击点赞。连点攒在一起发，失败不提示也不重发
    public func like() throws {
        guard AweClient.shared.session == .signedIn else { throw AweError.needsLogin }
        #if DEBUG
        if DebugInbox.isOn { return }
        #endif
        taps += 1
        guard liking == nil else { return }
        liking = Task { [weak self] in
            while let self, self.taps > 0, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                let n = min(self.taps, 15)
                self.taps = 0
                guard !Task.isCancelled, let web = self.page.web else { break }
                let r = try? await web.callAsyncJavaScript(DYLiveScripts.like, arguments: ["count": n], contentWorld: .page) as? String
                DYLiveModel.log("DDLIKE live n=\(n) \(r ?? "-")")
            }
            if !Task.isCancelled { self?.liking = nil }
        }
    }

    // MARK: 网页

    private static var lean: Lean?
    /// 只要聊天，图片、字体、音视频都不下载
    private struct Lean {
        let list: WKContentRuleList
        func apply(_ c: WKUserContentController) { c.add(list) }
        @MainActor static func compile(_ done: @escaping @MainActor (Lean) -> Void) {
            guard lean == nil else { return }
            let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","font","media"]},"action":{"type":"block"}}]"#
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "awe-live-lean-1", encodedContentRuleList: rules) { list, _ in
                if let list { MainActor.assumeIsolated { done(Lean(list: list)) } }
            }
        }
    }

    private final class Tap: NSObject, WKScriptMessageHandler {
        var receive: ((String, Data) -> Void)?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            guard let b = m.body as? [String: Any], let kind = b["k"] as? String, let s = b["b"] as? String, let d = Data(base64Encoded: s) else { return }
            receive?(kind, d)
        }
    }
}
