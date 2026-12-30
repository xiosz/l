// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Compression

/// 直播间弹幕的数据层：直播间网页自己连 WebSocket / 拉 im/fetch（签名跟着官方走），
/// 我们在网页里只截下它收到的原始字节（见 DYLiveScripts.hook），在这里解 gzip + protobuf，
/// 按消息类型原生显示：文字弹幕、表情、礼物（带礼物图）、进场、点赞、关注 / 分享、下播。
/// 以前是每秒抓一次页面渲染出来的文字：只有文字、还要等页面渲染。
///

// MARK: - 无 schema 的 protobuf 读取

enum DYLivePB {
    typealias Fields = [Int: [Value]]
    enum Value {
        case int(UInt64)
        case bytes(Data)
        var int: UInt64? { if case .int(let v) = self { return v }; return nil }
        var data: Data? { if case .bytes(let d) = self { return d }; return nil }
    }

    static func decode(_ d: Data) -> Fields? {
        let b = [UInt8](d)
        var out: Fields = [:]
        var i = 0
        func varint() -> UInt64? {
            var shift: UInt64 = 0, v: UInt64 = 0
            while i < b.count, shift <= 63 {
                let x = b[i]; i += 1
                v |= UInt64(x & 0x7f) << shift
                if x & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while i < b.count {
            guard let key = varint() else { return nil }
            let n = Int(key >> 3), wire = key & 7
            guard n > 0 else { return nil }
            switch wire {
            case 0: guard let v = varint() else { return nil }; out[n, default: []].append(.int(v))
            case 1: guard i + 8 <= b.count else { return nil }; out[n, default: []].append(.bytes(Data(b[i..<i + 8]))); i += 8
            case 2:
                guard let len = varint(), len <= UInt64(b.count - i) else { return nil }
                out[n, default: []].append(.bytes(Data(b[i..<i + Int(len)]))); i += Int(len)
            case 5: guard i + 4 <= b.count else { return nil }; out[n, default: []].append(.bytes(Data(b[i..<i + 4]))); i += 4
            default: return nil
            }
        }
        return out
    }
}

extension DYLivePB.Fields {
    func int(_ n: Int) -> UInt64 { self[n]?.first?.int ?? 0 }
    func data(_ n: Int) -> Data? { self[n]?.first?.data }
    func string(_ n: Int) -> String { data(n).flatMap { String(data: $0, encoding: .utf8) } ?? "" }
    func sub(_ n: Int) -> DYLivePB.Fields? { data(n).flatMap(DYLivePB.decode) }
    func subs(_ n: Int) -> [DYLivePB.Fields] { (self[n] ?? []).compactMap { $0.data.flatMap(DYLivePB.decode) } }
}

// MARK: - gzip

enum DYGzip {
    static func isGzip(_ d: Data) -> Bool { d.count > 18 && d[d.startIndex] == 0x1f && d[d.startIndex + 1] == 0x8b }

    /// 解 gzip（RFC 1952）：跳过头部，剩下的原始 deflate 交给系统 Compression（COMPRESSION_ZLIB 就是原始 deflate）
    static func inflate(_ d: Data) -> Data? {
        let b = [UInt8](d)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return nil }
        let flags = b[3]
        var i = 10
        if flags & 0x04 != 0 { guard i + 2 <= b.count else { return nil }; i += 2 + Int(b[i]) | Int(b[i + 1]) << 8 }
        if flags & 0x08 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
        if flags & 0x10 != 0 { while i < b.count, b[i] != 0 { i += 1 }; i += 1 }
        if flags & 0x02 != 0 { i += 2 }
        guard i < b.count - 8 else { return nil }
        let isize = Int(b[b.count - 4]) | Int(b[b.count - 3]) << 8 | Int(b[b.count - 2]) << 16 | Int(b[b.count - 1]) << 24
        let deflated = Array(b[i..<(b.count - 8)])
        var capacity = max(isize, deflated.count * 4, 1024)
        for _ in 0..<4 {
            var out = [UInt8](repeating: 0, count: capacity)
            let n = compression_decode_buffer(&out, capacity, deflated, deflated.count, nil, COMPRESSION_ZLIB)
            if n > 0, n < capacity || n == isize { return Data(out[0..<n]) }
            capacity *= 4
        }
        return nil
    }
}

// MARK: - 消息

/// 用户名前的小徽章（等级 / 粉丝团 / 管理等，官方下发的就是图片）。aspect = 宽 / 高
struct DYLiveBadge: Equatable, Hashable {
    var url: String
    var aspect: Double
}

/// 直播间头部要的状态：本场点赞、在线人数、前三名观众头像。只更新收到的那几项。
struct DYLiveRoomStats: Equatable {
    var likeTotal: Int? = nil
    var online: Int? = nil
    var topViewers: [String]? = nil

    var isEmpty: Bool { likeTotal == nil && online == nil && topViewers == nil }

    mutating func apply(_ u: DYLiveRoomStats) {
        if let v = u.likeTotal { likeTotal = max(v, likeTotal ?? 0) }   // 点赞只增不减（乱序的旧帧不能把数字拉回去）
        if let v = u.online { online = v }
        if let v = u.topViewers { topViewers = v }
    }

    /// 官方写法：一万以下原数，以上「1.2万」
    static func short(_ n: Int) -> String {
        guard n >= 10_000 else { return String(n) }
        let w = Double(n) / 10_000
        let s = w >= 100 ? String(format: "%.0f", w) : String(format: "%.1f", w)
        return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "万"
    }
}

/// 一条直播间消息（界面用）
struct DYLiveIMEvent: Equatable, Identifiable {
    enum Kind: String, Equatable { case chat, emoji, gift, member, like, social, ended }
    var id: String              // 服务端 msgId；礼物连击合并时用「人+礼物+组」做键
    var kind: Kind
    var user: String
    var text: String            // 弹幕原文（含 [表情] 代码）/ 系统消息文案
    var image: String? = nil    // 礼物图 / 大表情图
    var giftName: String = ""
    var count: Int = 0          // 礼物个数（连击累计）
    var badges: [DYLiveBadge] = []
}

enum DYLiveIM {
    /// 一帧网页收到的数据 → 消息列表。
    /// - ws：WebSocket 帧（PushFrame），payload 一般 gzip
    /// - fetch：im/fetch 回包（Response），可能 gzip
    static func events(fromFrame raw: Data, kind: String) -> (events: [DYLiveIMEvent], methods: [String], stats: DYLiveRoomStats) {
        var body = raw
        if kind == "ws" {
            guard let frame = DYLivePB.decode(raw), let payload = frame.data(8) else { return ([], [], .init()) }
            // payloadType（field 7）不是 msg 的（心跳 / ack）跳过
            let type = frame.string(7)
            if !type.isEmpty, type != "msg" { return ([], [], .init()) }
            body = payload
        }
        if DYGzip.isGzip(body) { guard let unzipped = DYGzip.inflate(body) else { return ([], [], .init()) }; body = unzipped }
        guard let response = DYLivePB.decode(body) else { return ([], [], .init()) }
        var out: [DYLiveIMEvent] = [], methods: [String] = [], stats = DYLiveRoomStats()
        for m in response.subs(1) {
            let method = m.string(1)
            methods.append(method)
            guard let payload = m.data(2), let p = DYLivePB.decode(payload) else { continue }
            if let e = event(method: method, msgID: m.int(3), p) { out.append(e) }
            if let u = roomStats(method: method, p) { stats.apply(u) }
        }
        return (out, methods, stats)
    }

    /// 头部状态（2026-11-28 真实数据核对过字段号）：
    /// - WebcastLikeMessage 3 = 本场点赞总数
    /// - WebcastRoomStatsMessage 5 / WebcastRoomUserSeqMessage 3 = 在线人数
    /// - WebcastRoomRankMessage 2 = 前几名观众，每项 1 是用户（9 头像）
    static func roomStats(method: String, _ p: DYLivePB.Fields) -> DYLiveRoomStats? {
        switch method {
        case "WebcastLikeMessage":
            let total = p.int(3)
            return total > 0 ? DYLiveRoomStats(likeTotal: Int(total)) : nil
        case "WebcastRoomStatsMessage":
            let n = p.int(5)
            return n > 0 ? DYLiveRoomStats(online: Int(n)) : nil
        case "WebcastRoomUserSeqMessage":
            let n = p.int(3)
            return n > 0 ? DYLiveRoomStats(online: Int(n)) : nil
        case "WebcastRoomRankMessage":
            let avatars = p.subs(2).compactMap { imageURL($0.sub(1)?.sub(9)) }
            return DYLiveRoomStats(topViewers: Array(avatars.prefix(3)))
        default:
            return nil
        }
    }


    /// 用户的徽章（field 21，repeated Image；图里 3 高 4 宽）。最多 3 个，跟官方一样排在昵称前
    static func badges(_ user: DYLivePB.Fields?) -> [DYLiveBadge] {
        guard let user else { return [] }
        return Array(user.subs(21).compactMap { img -> DYLiveBadge? in
            guard let url = imageURL(img) else { return nil }
            let h = Double(img.int(3)), w = Double(img.int(4))
            return DYLiveBadge(url: url, aspect: h > 0 && w > 0 ? w / h : 1)
        }.prefix(3))
    }

    static func nickname(_ user: DYLivePB.Fields?) -> String { user?.string(3) ?? "" }

    /// Image：url_list 是 field 1（repeated string）
    static func imageURL(_ image: DYLivePB.Fields?) -> String? {
        guard let image else { return nil }
        for v in image[1] ?? [] { if let s = v.data.flatMap({ String(data: $0, encoding: .utf8) }), s.hasPrefix("http") { return s } }
        return nil
    }

    static func event(method: String, msgID: UInt64, _ p: DYLivePB.Fields) -> DYLiveIMEvent? {
        let id = String(msgID)
        switch method {
        case "WebcastChatMessage":
            let text = p.string(3)
            guard !text.isEmpty else { return nil }
            return DYLiveIMEvent(id: id, kind: .chat, user: nickname(p.sub(2)), text: text, badges: badges(p.sub(2)))
        case "WebcastEmojiChatMessage":
            // emojiContent（Text，field 4）里的图片片段；没有就用 defaultContent（field 5）
            let pieces = p.sub(4)?.subs(4) ?? []
            let url = pieces.lazy.compactMap { imageURL($0.sub(8)?.sub(1)) }.first
            return DYLiveIMEvent(id: id, kind: .emoji, user: nickname(p.sub(2)), text: p.string(5), image: url)
        case "WebcastGiftMessage":
            let gift = p.sub(15)
            let name = gift?.string(16) ?? ""
            let user = p.sub(7)
            let count = Int(max(p.int(29), p.int(5), p.int(6), 1))
            // 连击：同一个人、同一个礼物、同一组（groupId field 11）合成一条，个数往上加
            let key = "gift:\(user?.int(1) ?? 0):\(p.int(2)):\(p.int(11))"
            return DYLiveIMEvent(id: key, kind: .gift, user: nickname(user), text: "送出了 \(name.isEmpty ? "礼物" : name)",
                                 image: imageURL(gift?.sub(1)) ?? imageURL(gift?.sub(21)), giftName: name, count: count,
                                 badges: badges(user))
        case "WebcastMemberMessage":
            let user = nickname(p.sub(2))
            guard !user.isEmpty else { return nil }
            return DYLiveIMEvent(id: id, kind: .member, user: user, text: "来了")
        case "WebcastLikeMessage":
            let user = nickname(p.sub(5))
            guard !user.isEmpty else { return nil }
            return DYLiveIMEvent(id: id, kind: .like, user: user, text: "为主播点赞了", count: max(0, Int(truncatingIfNeeded: p.int(2))))
        case "WebcastSocialMessage":
            let user = nickname(p.sub(2))
            guard !user.isEmpty else { return nil }
            let action = p.int(4)
            return DYLiveIMEvent(id: id, kind: .social, user: user, text: action == 1 ? "关注了主播" : "分享了直播间")
        case "WebcastControlMessage":
            return p.int(2) == 3 ? DYLiveIMEvent(id: id, kind: .ended, user: "", text: "直播已结束") : nil
        default:
            return nil
        }
    }

    /// 进场 / 点赞不进聊天列表，只留最新一条当滚动提示
    static func split(_ events: [DYLiveIMEvent]) -> (list: [DYLiveIMEvent], ticker: DYLiveIMEvent?) {
        let passing: (DYLiveIMEvent) -> Bool = { $0.kind == .member || $0.kind == .like }
        return (events.filter { !passing($0) }, events.last(where: passing))
    }

    /// 并进已有列表：礼物连击更新同一条（个数取大的、挪到最后）；其它按 id 去重。只留最近 limit 条。
    static func merge(_ list: [DYLiveIMEvent], _ new: [DYLiveIMEvent], limit: Int = 60) -> [DYLiveIMEvent] {
        var out = list
        for e in new {
            if let i = out.firstIndex(where: { $0.id == e.id }) {
                guard e.kind == .gift else { continue }
                var g = out.remove(at: i)
                g.count = max(g.count, e.count)
                out.append(g)
            } else {
                out.append(e)
            }
        }
        return Array(out.suffix(limit))
    }
}
