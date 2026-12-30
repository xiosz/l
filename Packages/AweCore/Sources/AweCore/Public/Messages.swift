// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation

// MARK: - 会话

public struct Conversation: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let name: String
    public let avatar: URL?
    public let preview: String
    public let date: Date?
    public var unread: Int
    public var isPinned: Bool
    public var isMuted: Bool
    public let isGroup: Bool
    public let isStranger: Bool
    public private(set) var streak: Streak?
    let lastID: String
    let peerUID: String
    let peerSec: String

    /// 单聊的对方，群聊为空
    public var peer: Author? {
        isGroup ? nil : Author(.init(name: name, avatar: avatar?.absoluteString, secUid: peerSec, uid: peerUID))
    }
    /// 官方分享框里认的联系人标识
    var recipient: String { isGroup ? "2|" + id : "1|" + peerUID }

    /// 还没聊过的人：从对方主页发起
    public init(with author: Author) {
        id = ""
        name = author.name
        avatar = author.avatar
        preview = ""
        date = nil
        unread = 0
        isPinned = false
        isMuted = false
        isGroup = false
        isStranger = false
        lastID = ""
        peerUID = author.uid ?? ""
        peerSec = author.secUid ?? ""
    }

    init(_ c: DYIMConversation, user: DYIMUser?, me: UInt64) {
        id = c.id
        isGroup = c.type == 2
        let title = isGroup ? c.name : user?.name ?? ""
        name = title.isEmpty ? (isGroup ? "群聊" : "抖音用户") : title
        avatar = (isGroup ? c.avatar : user?.avatar).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let mine = isGroup && c.last?.sender == me && me > 0
        preview = c.last.map { (mine ? "我：" : "") + $0.preview } ?? ""
        date = c.last.map { Date(timeIntervalSince1970: Double($0.createdMS) / 1000) }
        unread = c.unread
        isPinned = c.pinned
        isMuted = c.muted
        isStranger = false
        lastID = c.last?.id ?? ""
        streak = Streak(ext: c.coreExt.merging(c.settingExt) { a, _ in a })
        peerUID = c.peerUID > 0 ? String(c.peerUID) : ""
        peerSec = c.peerSec.isEmpty ? user?.sec ?? "" : c.peerSec
    }

    init(_ s: DYIMStranger, user: DYIMUser?) {
        id = s.id
        isGroup = false
        name = user.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "抖音用户"
        avatar = user.flatMap { URL(string: $0.avatar) }
        preview = s.last?.preview ?? ""
        date = s.last.map { Date(timeIntervalSince1970: Double($0.createdMS) / 1000) }
        unread = s.unread
        isPinned = false
        isMuted = false
        isStranger = true
        lastID = s.last?.id ?? ""
        peerUID = s.peerUID > 0 ? String(s.peerUID) : ""
        peerSec = s.peerSec.isEmpty ? user?.sec ?? "" : s.peerSec
    }

    static func order(_ a: Conversation, _ b: Conversation) -> Bool {
        a.isPinned != b.isPinned ? a.isPinned : (a.date ?? .distantPast) > (b.date ?? .distantPast)
    }
}

/// 会话列表。上次的列表存在本机，打开就有，随后跟服务器对一遍
@MainActor
@Observable
public final class Inbox {
    public static let shared = Inbox()

    public private(set) var conversations: [Conversation] = []
    public private(set) var strangers: [Conversation] = []
    public private(set) var hasLoaded = false
    public private(set) var error: String?
    public var unread: Int { conversations.reduce(0) { $0 + ($1.isMuted ? 0 : $1.unread) } }
    public var strangerUnread: Int { strangers.reduce(0) { $0 + $1.unread } }

    /// 本机状态：读过的不等服务器回写；删掉的不会被同步带回来，除非对方又发了新消息
    private struct Local: Codable {
        var list: [Conversation] = []
        var read: [String: String] = [:]
        var deleted: [String: Date] = [:]
        var shared: [Conversation]?
    }
    @ObservationIgnored private var local = Local()
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    private static let file = URL.cachesDirectory.appending(path: "inbox.json")

    private init() {
        guard let d = try? Data(contentsOf: Self.file), let l = try? JSONDecoder().decode(Local.self, from: d) else { return }
        local = l
        conversations = l.list
    }

    /// 退出或换号：全部清空
    func reset() {
        running?.cancel()
        running = nil
        local = Local()
        conversations = []
        strangers = []
        hasLoaded = false
        error = nil
        lastRefresh = .distantPast
        try? FileManager.default.removeItem(at: Self.file)
        DYNativeIM.shared.resetForAccountChange()
        ChatStore.clear()
        DYChatPage.close()
        DYSharePage.reset()
    }

    /// minInterval：离上次同步不到这么多秒就不请求
    public func refresh(minInterval: Double = 0) async {
        if let running { return await running.value }
        guard AweClient.shared.session == .signedIn, Date.now.timeIntervalSince(lastRefresh) >= minInterval else { return }
        let t = Task { await load() }
        running = t
        await t.value
        if running == t { running = nil }
    }

    private func load() async {
        let bridge = AweClient.shared.bridge, im = DYNativeIM.shared, generation = AweClient.shared.generation
        do {
            let all = try await im.loadConversations(maxPages: 10)
            guard !Task.isCancelled, generation == AweClient.shared.generation else { return }
            let list = all.filter { !$0.hiddenInMainList }
            let users = await im.users(list.filter { $0.type == 1 }.map { ($0.peerUID, $0.peerSec) }, bridge: bridge)
            guard !Task.isCancelled, generation == AweClient.shared.generation else { return }
            conversations = settle(list.map { Conversation($0, user: users[String($0.peerUID)], me: im.selfUID) })
            local.list = conversations
            save()
            if !hasLoaded { logStreaks(list) }
            hasLoaded = true
            error = nil
            lastRefresh = .now
        } catch {
            guard !Task.isCancelled, generation == AweClient.shared.generation else { return }
            hasLoaded = true
            if case DYIMError.noLogin = error { self.error = "登录已失效，请重新登录" } else if conversations.isEmpty { self.error = "暂时无法加载，请稍后重试" }
        }
    }

    /// 火花的原始数据只有真账号才有，每次启动记几条，显示不对时好查。只有天数、时间和等级
    private func logStreaks(_ list: [DYIMConversation]) {
        for c in list.prefix(8) {
            let ext = c.coreExt.merging(c.settingExt) { a, _ in a }.filter { $0.key.contains("consecutive") }
            DYLiveModel.log("DDSTREAK \(Streak(ext: ext)?.text ?? "无") \(ext.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.prefix(400))" }.joined(separator: " "))")
        }
    }

    public func refreshStrangers() async {
        guard AweClient.shared.session == .signedIn, let list = try? await DYNativeIM.shared.strangerConversations().items else { return }
        let users = await DYNativeIM.shared.users(list.map { ($0.peerUID, $0.peerSec) }, bridge: AweClient.shared.bridge)
        strangers = settle(list.map { Conversation($0, user: users[String($0.peerUID)]) })
    }

    private func settle(_ rows: [Conversation]) -> [Conversation] {
        rows.compactMap { row in
            if let gone = local.deleted[row.id] {
                guard let d = row.date, d > gone else { return nil }
                local.deleted[row.id] = nil
            }
            var r = row
            if !row.lastID.isEmpty, local.read[row.id] == row.lastID { r.unread = 0 }
            return r
        }
        .sorted(by: Conversation.order)
    }

    private func save() { try? JSONEncoder().encode(local).write(to: Self.file, options: .atomic) }

    private func edit(_ id: String, _ change: (inout Conversation) -> Void) {
        if let i = conversations.firstIndex(where: { $0.id == id }) { change(&conversations[i]); conversations.sort(by: Conversation.order) }
        if let i = strangers.firstIndex(where: { $0.id == id }) { change(&strangers[i]) }
        local.list = conversations
        save()
    }

    /// 本机立刻清掉未读，同时告诉服务器
    func markRead(_ c: Conversation, last: DYIMMessage?) {
        guard !c.id.isEmpty else { return }
        let unread = (conversations + strangers).first { $0.id == c.id }?.unread ?? 0
        local.read[c.id] = last?.id ?? c.lastID
        edit(c.id) { $0.unread = 0 }
        guard unread > 0, !c.isStranger else { return }
        Task { try? await DYNativeIM.shared.markRead(c.id, last: last) }
    }

    public func setPinned(_ c: Conversation, _ on: Bool) async throws { try await set(c, { $0.isPinned = on }, { $0.isPinned = !on }, pin: on) }
    public func setMuted(_ c: Conversation, _ on: Bool) async throws { try await set(c, { $0.isMuted = on }, { $0.isMuted = !on }, mute: on) }

    /// 先改界面，服务器没接受再改回来
    private func set(_ c: Conversation, _ apply: (inout Conversation) -> Void, _ undo: (inout Conversation) -> Void, pin: Bool? = nil, mute: Bool? = nil) async throws {
        edit(c.id, apply)
        do { try await DYNativeIM.shared.setConversationSetting(c.id, pin: pin, mute: mute) } catch {
            edit(c.id, undo)
            throw AweError.from(error)
        }
    }

    /// 只删自己这边的会话和记录
    public func delete(_ c: Conversation) async throws {
        do { try await DYNativeIM.shared.deleteConversation(c.id) } catch { throw AweError.from(error) }
        conversations.removeAll { $0.id == c.id }
        strangers.removeAll { $0.id == c.id }
        local.deleted[c.id] = .now
        local.list = conversations
        save()
        ChatStore.remove(c.id)
    }

    /// 跟这个人聊过就用原来的会话，没有就是一条新的
    public func conversation(with author: Author) -> Conversation {
        conversations.first { c in !c.isGroup && ((author.uid.map { $0 == c.peerUID } ?? false) || (author.secUid.map { $0 == c.peerSec } ?? false)) }
            ?? Conversation(with: author)
    }

    /// 上次分享给了哪些人，只记最近一次
    public var lastShared: [Conversation] {
        (local.shared ?? []).map { c in conversations.first { $0.recipient == c.recipient } ?? c }
    }

    /// 把作品挨个发给这些人，发完一个报一个，成功是 nil。以抖音的回执为准，结果不明时不会重发
    public func share(_ post: Post, to list: [Conversation], note: String, sent: (Conversation, AweError?) -> Void) async throws {
        #if DEBUG
        if DebugInbox.isOn {
            local.shared = list
            for (i, c) in list.enumerated() {
                try? await Task.sleep(for: .seconds(0.9))
                sent(c, ProcessInfo.processInfo.environment["AWE_JS"] == "fail" && i == 1 ? .failed("分享失败，请稍后重试") : nil)
            }
            return
        }
        #endif
        guard AweClient.shared.session == .signedIn else { throw AweError.needsLogin }
        local.shared = list
        save()
        let generation = AweClient.shared.generation
        for (i, c) in list.enumerated() {
            // 一口气连发会被当成机器，隔开一点
            if i > 0 { try? await Task.sleep(for: .seconds(.random(in: 1.4...2.4))) }
            // 中途换了账号，剩下的不能用新账号发
            guard generation == AweClient.shared.generation else { sent(c, .needsLogin); continue }
            do {
                try await DYSharePage.send(post.raw.webURL, to: c.recipient, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
                sent(c, nil)
            } catch {
                let e = await AweClient.shared.verified(AweError.from(error))
                DYLiveModel.log("DDFORWARD 没发成 群=\(c.isGroup) \(e.localizedDescription)")
                sent(c, .from(e))
            }
        }
        lastRefresh = .distantPast
    }

    #if DEBUG
    func fixture(_ list: [Conversation], strangers s: [Conversation]) { conversations = list; strangers = s; hasLoaded = true }
    #endif
}

// MARK: - 聊天

public struct ChatMessage: Identifiable, Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        case text(String)
        case sticker(URL?, aspect: Double)
        /// key：解密密钥，交给 ImageStore
        case image(URL?, key: String, aspect: Double)
        case post(id: String, cover: URL?, title: String, author: String, aspect: Double)
        case system(String)
        case unsupported
    }
    public enum State: Equatable, Sendable { case sent, sending, failed, unconfirmed }

    public let id: String
    public let body: Body
    public let isMine: Bool
    public let date: Date
    public let state: State
    /// 群聊里显示是谁说的
    public let sender: Author?
    let serverID: UInt64

    init(_ m: DYIMMessage, me: UInt64, user: DYIMUser?) {
        id = m.rowKey
        serverID = m.serverID
        isMine = m.sender == me && me > 0
        date = Date(timeIntervalSince1970: Double(m.createdMS) / 1000)
        state = m.serverID > 0 ? .sent : m.status == DYIMMessage.sending ? .sending : m.status == DYIMMessage.sendFailed ? .failed : m.status == DYIMMessage.sendUnconfirmed ? .unconfirmed : .sent
        sender = user.map { Author(.init(name: $0.name, avatar: $0.avatar, secUid: $0.sec, uid: $0.uid)) }
        func ratio(_ w: Int, _ h: Int, _ fallback: Double) -> Double { w > 0 && h > 0 ? Double(w) / Double(h) : fallback }
        switch m.body {
        case .text(let t): body = .text(t)
        case .sticker(let u, let w, let h): body = .sticker(u, aspect: ratio(w, h, 1))
        case .image(let u, let w, let h, let k): body = .image(u, key: k, aspect: ratio(w, h, 0.75))
        case .video(let id, let u, let t, let a, let w, let h): body = .post(id: id, cover: u, title: t, author: a, aspect: ratio(w, h, 9.0 / 16))
        case .recalled: body = .system("消息已撤回")
        case .system(let t): body = .system(t)
        case .unsupported: body = .unsupported
        }
    }
}

/// 一段聊天：打开先给本机存的最近几十条，再跟服务器对；开着的时候隔几秒看一次新消息
@MainActor
@Observable
public final class Chat {
    public private(set) var conversation: Conversation
    public private(set) var messages: [ChatMessage] = []
    public private(set) var hasMore = false
    public private(set) var isLoading = true
    public private(set) var error: String?

    @ObservationIgnored private var raw: [DYIMMessage] = []
    @ObservationIgnored private var users: [String: DYIMUser] = [:]
    @ObservationIgnored private var remote: DYIMConversation?
    @ObservationIgnored private var oldest: UInt64 = 0
    public private(set) var needsLogin = false
    @ObservationIgnored private var loadingOlder = false
    public private(set) var olderLoadFailed = false
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var images: [String: Data] = [:]
    private var im: DYNativeIM { .shared }
    private var me: UInt64 { im.selfUID }

    public init(_ c: Conversation) {
        conversation = c
        raw = c.id.isEmpty ? [] : ChatStore.load(c.id)
        rebuild()
    }

    /// 界面开着就一直跑，离开时随任务一起取消
    public func run() async {
        #if DEBUG
        if DebugInbox.isOn { DebugInbox.fill(self); return }
        #endif
        needsLogin = false
        // 登录失效了就别再一直问
        while !Task.isCancelled, !needsLogin {
            await refresh()
            // 刚打开、刚发完时 2 秒看一次，之后 5 秒一次
            try? await Task.sleep(for: .seconds(round < 6 ? 2 : 5))
            round += 1
        }
        DYChatPage.rest()
    }

    private func resolve() async throws -> DYIMConversation? {
        if let remote { return remote }
        if conversation.id.isEmpty {
            guard let c = Inbox.shared.conversations.first(where: { !$0.isGroup && !$0.peerUID.isEmpty && $0.peerUID == conversation.peerUID }) else { return nil }
            conversation = c
        }
        remote = try await im.conversation(conversation.id)
        return remote
    }

    private func refresh() async {
        defer { isLoading = false }
        do {
            guard let c = try await resolve() else { return }
            let page = try await im.messagePage(c, before: 0)
            merge(page.messages)
            if oldest == 0 {
                oldest = page.messages.map(\.index).min() ?? 0
                hasMore = page.hasMore && oldest > 0
            }
            error = nil
            await loadSenders()
            Inbox.shared.markRead(conversation, last: raw.last { $0.serverID > 0 })
        } catch {
            guard !Task.isCancelled else { return }
            DYLiveModel.log("DDCHAT 加载失败 \(error)")
            // 原生 IM 的 session 刚被网页发私信转过：资料接口还读得到就是登录没掉，下一轮用新 cookie 再试
            if case DYIMError.noLogin = error {
                if await AweClient.shared.stillSignedIn() { return }
                needsLogin = true
            }
            if raw.isEmpty { self.error = needsLogin ? "登录已失效，请重新登录" : "暂时无法加载，请稍后重试" }
        }
    }

    public func loadOlder() async {
        guard hasMore, !loadingOlder, oldest > 0, let c = remote else { return }
        loadingOlder = true
        olderLoadFailed = false
        defer { loadingOlder = false }
        guard let page = try? await im.messagePage(c, before: oldest) else {
            olderLoadFailed = !Task.isCancelled
            return
        }
        merge(page.messages)
        let first = page.messages.map(\.index).min() ?? 0
        hasMore = page.hasMore && first > 0 && first < oldest
        if first > 0 { oldest = min(oldest, first) }
    }

    private func loadSenders() async {
        var need: [String: (UInt64, String)] = [:]
        for m in raw where m.sender > 0 && users[String(m.sender)] == nil && !m.secSender.isEmpty { need[String(m.sender)] = (m.sender, m.secSender) }
        guard !need.isEmpty else { return }
        let got = await im.users(need.values.map { ($0.0, $0.1) }, bridge: AweClient.shared.bridge)
        guard !got.isEmpty else { return }
        users.merge(got) { _, b in b }
        rebuild()
    }

    private func merge(_ incoming: [DYIMMessage]) {
        var byID = Dictionary(raw.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // 自己刚发的占位，服务器上出现同样内容就换成正式的
        for (k, l) in byID where l.serverID == 0 && l.status != DYIMMessage.sendFailed {
            let known = Set(raw.filter { $0.serverID > 0 }.map(\.serverID))
            if incoming.contains(where: { m in
                m.serverID > 0 && !known.contains(m.serverID) && m.sender == me && abs(Int64(m.createdMS) - Int64(l.createdMS)) < 120_000
                    && (l.type == Self.localImage ? { if case .image = m.body { true } else { false } }() : m.text == l.text)
            }) { byID[k] = nil; images[k] = nil }
        }
        for m in incoming where m.visible(to: me) { byID[m.id] = m }
        let next = byID.values.sorted { ($0.createdMS, $0.index) < ($1.createdMS, $1.index) }
        guard next != raw else { return }
        raw = next
        rebuild()
        ChatStore.save(conversation.id, raw.filter { $0.serverID > 0 }.suffix(60))
    }

    private func rebuild() {
        let mine = me
        messages = raw.map { ChatMessage($0, me: $0.serverID == 0 ? $0.sender : mine, user: users[String($0.sender)] ?? im.cachedUser(uid: $0.sender)) }
    }

    // MARK: 发送

    /// 点进输入框：把发送要用的网页先开着
    public func composeBegan() { if AweClient.shared.session == .signedIn { DYChatPage.warm() } }

    public func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let content = (try? JSONSerialization.data(withJSONObject: ["aweType": 700, "text": text])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        push(content, type: 7) { await DYChatPage.send(text, conversation: $0, peer: $1) }
    }

    /// data：JPEG
    public func send(image data: Data) {
        let id = push("{}", type: Self.localImage) { await DYChatPage.send(image: data, conversation: $0, peer: $1) }
        images[id] = data
    }

    /// 本地占位图片的内容
    public func localImage(_ m: ChatMessage) -> Data? { images[m.id] ?? images[m.id.replacingOccurrences(of: "c:", with: "")] }

    /// 没发出去的点一下重发；结果不明的不提供重发
    public func retry(_ m: ChatMessage) {
        guard m.state == .failed, let i = raw.firstIndex(where: { $0.rowKey == m.id }) else { return }
        let old = raw.remove(at: i)
        rebuild()
        if let d = images.removeValue(forKey: old.id) { send(image: d) } else if let t = old.text { send(t) }
    }

    /// 只删自己这边的
    public func delete(_ m: ChatMessage) async throws {
        if m.serverID > 0 {
            do { try await im.deleteMessage(conversation.id, serverID: m.serverID) } catch { throw AweError.from(error) }
        }
        raw.removeAll { $0.rowKey == m.id }
        rebuild()
        ChatStore.save(conversation.id, raw.filter { $0.serverID > 0 }.suffix(60))
    }

    private static let localImage = -7

    @discardableResult
    private func push(_ content: String, type: Int, _ send: @escaping (String, String?) async -> DYChatPage.Outcome) -> String {
        var m = DYIMMessage(serverID: 0, type: type, sender: max(me, 1), createdMS: UInt64(Date.now.timeIntervalSince1970 * 1000), content: content)
        m.clientID = "local-" + UUID().uuidString
        m.status = DYIMMessage.sending
        raw.append(m)
        rebuild()
        let local = m.clientID, before = DYIMMessageBaseline(serverIDs: Set(raw.map(\.serverID)), clientIDs: Set(raw.map(\.clientID)))
        Task {
            let r = await send(conversation.id, conversation.peerUID.isEmpty ? nil : conversation.peerUID)
            if case .notSent(let why) = r {
                AweClient.log("DDCHAT not-sent \(why)")
                mark(local, DYIMMessage.sendFailed)
                return
            }
            // 网页发完抖音换了 sessionid，原生读要用新的，不然这条会被判 session 异常
            DYNativeCookies.invalidate()
            // 新会话：第一条发出去之后才有会话 id
            if conversation.id.isEmpty { await Inbox.shared.refresh() }
            round = 0
            guard let c = try? await resolve() else { mark(local, DYIMMessage.sendUnconfirmed); return }
            let seen = await im.deliveryState(c, clientID: "", text: m.text ?? "", since: m.createdMS, baseline: before, attempts: 6)
            if let page = try? await im.messagePage(c, before: 0) { merge(page.messages) }
            // 网页可能把文字改写过（表情之类），按内容对不上，但服务器确认只多了这一条
            if seen == .delivered { raw.removeAll { $0.clientID == local }; rebuild() } else { mark(local, DYIMMessage.sendUnconfirmed) }
        }
        return local
    }

    private func mark(_ clientID: String, _ status: Int) {
        guard let i = raw.firstIndex(where: { $0.serverID == 0 && $0.clientID == clientID }) else { return }
        raw[i].status = status
        rebuild()
    }

    #if DEBUG
    func fixture(_ list: [DYIMMessage], users u: [String: DYIMUser]) { raw = list; users = u; isLoading = false; rebuild() }
    #endif
}

/// 每个会话最近 60 条存本机，换号时整个清掉
enum ChatStore {
    private struct Item: Codable { let s: UInt64; let t: Int; let u: UInt64; let c: UInt64; let b: String; let sec: String; let i: UInt64; let v: UInt64; let cid: String }
    private static let dir = URL.cachesDirectory.appending(path: "chats", directoryHint: .isDirectory)
    private static func file(_ id: String) -> URL {
        dir.appending(path: id.replacingOccurrences(of: "[^A-Za-z0-9]", with: "_", options: .regularExpression) + ".json")
    }
    static func load(_ id: String) -> [DYIMMessage] {
        guard let d = try? Data(contentsOf: file(id)), let items = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
        return items.map {
            var m = DYIMMessage(serverID: $0.s, type: $0.t, sender: $0.u, createdMS: $0.c, content: $0.b)
            m.secSender = $0.sec; m.index = $0.i; m.indexV2 = $0.v; m.clientID = $0.cid
            return m
        }
    }
    static func save(_ id: String, _ list: ArraySlice<DYIMMessage>) {
        guard !id.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let items = list.map { Item(s: $0.serverID, t: $0.type, u: $0.sender, c: $0.createdMS, b: $0.content, sec: $0.secSender, i: $0.index, v: $0.indexV2, cid: $0.clientID) }
        try? JSONEncoder().encode(items).write(to: file(id), options: .atomic)
    }
    static func remove(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
    static func clear() { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: .cachesDirectory.appending(path: "im-users.json")) }
}
