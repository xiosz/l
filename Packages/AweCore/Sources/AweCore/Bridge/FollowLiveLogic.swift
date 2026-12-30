// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CoreGraphics

/// 关注直播接口的匿名统计。不含房间、流地址或用户标识。
struct DYFollowLiveStats: Equatable, Decodable {
    var http: Int
    var code: Int?
    var hasList: Bool
    var list: Int
    var kept: Int
    var dropped: Int
    var parsed: Bool
}

enum DYFollowLiveKind: String, Equatable {
    case rooms
    case notLoggedIn
    case nobodyLive
    case filtered
    case unexpectedShape
    case requestFailed
    case decodeFailed
}

enum DYFollowLiveClassify {
    /// 空的 `items` 只有在接口明确给出空列表时才是「没人直播」。
    static func kind(status: Int, itemCount: Int, stats: DYFollowLiveStats?) -> DYFollowLiveKind {
        guard let stats else {
            if status == 200 && itemCount > 0 { return .rooms }
            if status == 200 { return .unexpectedShape }
            return .requestFailed
        }
        if stats.code == 8 { return .notLoggedIn }
        if !stats.parsed || stats.http != 200 { return .requestFailed }
        if let code = stats.code, code != 0 { return .requestFailed }
        if status != 200 { return .requestFailed }
        if itemCount > 0 { return .rooms }
        if stats.list > 0 && stats.kept == 0 { return .filtered }
        if stats.hasList && stats.list == 0 { return .nobodyLive }
        return .unexpectedShape
    }
}

/// 推荐直播与「从关注列表点进的单一直播间」之间的切换。不保存房间正文。
struct DYLiveVisit: Equatable {
    private(set) var roomIDs: [String] = []
    private(set) var currentID: String?
    private(set) var zoneID: String?
    private(set) var followed = false
    private var savedIDs: [String] = []
    private var savedID: String?
    private var savedZoneID: String?

    var acceptsRecommendation: Bool { !followed }

    mutating func replaceFeed(ids: [String], currentID: String?, zoneID: String?) {
        guard !followed else { return }
        roomIDs = ids
        self.currentID = currentID
        self.zoneID = zoneID
    }

    mutating func open(_ id: String) {
        if !followed {
            savedIDs = roomIDs
            savedID = currentID
            savedZoneID = zoneID
        }
        followed = true
        roomIDs = [id]
        currentID = id
    }

    @discardableResult
    mutating func leave() -> Bool {
        guard followed else { return false }
        roomIDs = savedIDs
        currentID = savedID
        zoneID = savedZoneID
        followed = false
        savedIDs = []
        savedID = nil
        savedZoneID = nil
        return true
    }

    mutating func clear() { self = DYLiveVisit() }
}

/// 关注列表只负责展示。播放地址单独解析，而且不放进缓存。
enum DYFollowLiveScripts {
    static let list = #"""
    const W = { aid: '6383', app_name: 'douyin_web', live_id: '1', device_platform: 'web', language: 'zh-CN', cookie_enabled: 'true',
      screen_width: '1440', screen_height: '900', browser_language: 'zh-CN', browser_platform: 'MacIntel', browser_name: 'Safari',
      browser_version: '26.0', channel: 'channel_pc_web' };
    const r = await req('GET', 'https://live.douyin.com/webcast/web/feed/follow/?' + new URLSearchParams(Object.assign({}, W,
      { enter_from: 'web_homepage_follow', scene: 'aweme_pc_follow_top' })).toString());
    const d = parse(r.t);
    const stats = (extra) => Object.assign({ http: r.s, code: d && Number.isFinite(Number(d.status_code)) ? Number(d.status_code) : null, hasList: !!(d && (Array.isArray(d.data) || (d.data && Array.isArray(d.data.data)))), list: 0, kept: 0, dropped: 0, parsed: !!d }, extra || {});
    if (!d) return JSON.stringify({ status: r.s === 200 ? 403 : r.s, items: [], stats: stats() });
    if (d.status_code) return JSON.stringify({ status: 401, items: [], stats: stats() });
    const arr = Array.isArray(d.data) ? d.data : ((d.data && d.data.data) || []);
    const toRoom = (room, roomRid) => {
      const su = room.stream_url || {}, o = room.owner || {};
      return { id: String(room.id_str || room.id || ''), webRid: String(roomRid || o.web_rid || ''), title: room.title || '',
        owner: o.nickname || '', avatar: first(o.avatar_thumb), cover: first(room.cover), ownerSec: o.sec_uid || null, ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 1,
        viewers: (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.stats && room.stats.user_count_str) || room.user_count_str || '',
        hls: su.hls_pull_url_map || {}, flv: compatibleLiveFLV(su), portrait: su.stream_orientation !== 2, def: su.default_resolution || null };
    };
    const out = [];
    let dropped = 0;
    for (const e of arr.slice(0, 30)) {
      const room = e.room || e.data || e;
      const x = toRoom(room, e.web_rid);
      if (x.id) out.push(x);
      else dropped++;
    }
    return JSON.stringify({ status: 200, items: out, stats: stats({ list: arr.length, kept: out.length, dropped }) });
    """#

    static let room = #"""
    const W = { aid: '6383', app_name: 'douyin_web', live_id: '1', device_platform: 'web', language: 'zh-CN', cookie_enabled: 'true',
      screen_width: '1440', screen_height: '900', browser_language: 'zh-CN', browser_platform: 'MacIntel', browser_name: 'Safari',
      browser_version: '26.0', channel: 'channel_pc_web' };
    const r = await req('GET', 'https://live.douyin.com/webcast/room/web/enter/?' + new URLSearchParams(Object.assign({}, W,
      { enter_from: 'web_live', enter_source: '', web_rid: rid })).toString());
    const d = parse(r.t);
    const stats = (extra) => Object.assign({ http: r.s, code: d && Number.isFinite(Number(d.status_code)) ? Number(d.status_code) : null, hasList: false, list: 0, kept: 0, dropped: 0, parsed: !!d }, extra || {});
    if (!d) return JSON.stringify({ status: r.s === 200 ? 403 : r.s, items: [], stats: stats() });
    if (d.status_code) return JSON.stringify({ status: 401, items: [], stats: stats() });
    const rm = d.data && d.data.data && d.data.data[0];
    const toRoom = (room, roomRid) => {
      const su = room.stream_url || {}, o = room.owner || {};
      return { id: String(room.id_str || room.id || ''), webRid: String(roomRid || o.web_rid || ''), title: room.title || '',
        owner: o.nickname || '', avatar: first(o.avatar_thumb), cover: first(room.cover), ownerSec: o.sec_uid || null, ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 0,
        viewers: (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.stats && room.stats.user_count_str) || room.user_count_str || '',
        hls: su.hls_pull_url_map || {}, flv: compatibleLiveFLV(su), portrait: su.stream_orientation !== 2, def: su.default_resolution || null };
    };
    if (!rm || rm.status !== 2) return JSON.stringify({ status: 200, items: [], stats: stats({ hasList: !!rm, list: rm ? 1 : 0, kept: 0, dropped: 1 }) });
    const x = toRoom(rm, rid);
    if (x.id && (Object.keys(x.hls).length || Object.keys(x.flv).length)) return JSON.stringify({ status: 200, items: [x], stats: stats({ hasList: true, list: 1, kept: 1, dropped: 0 }) });
    return JSON.stringify({ status: 200, items: [], stats: stats({ hasList: true, list: 1, kept: 0, dropped: 1 }) });
    """#
}

struct DYFollowMetadata: Equatable {
    var id: String
    var webRid: String
    var title: String
    var owner: String
    var avatar: String?
    var cover: String?
    var viewers: String
    var portrait: Bool
    /// 主播 sec_uid / uid / 关注状态（直播间关注、进主播主页用）
    var ownerSec: String? = nil
    var ownerUID: String? = nil
    var ownerFollow: Int? = nil

    func fillingEmpty(from fallback: DYFollowMetadata) -> DYFollowMetadata {
        DYFollowMetadata(
            id: id.isEmpty ? fallback.id : id,
            webRid: webRid.isEmpty ? fallback.webRid : webRid,
            title: title.isEmpty ? fallback.title : title,
            owner: owner.isEmpty ? fallback.owner : owner,
            avatar: avatar ?? fallback.avatar,
            cover: cover ?? fallback.cover,
            viewers: viewers.isEmpty ? fallback.viewers : viewers,
            portrait: portrait,
            ownerSec: ownerSec?.isEmpty == false ? ownerSec : fallback.ownerSec,
            ownerUID: ownerUID?.isEmpty == false ? ownerUID : fallback.ownerUID,
            // 任一来源说已关注就算已关注（关注列表进来的房间，进房接口可能不带 follow_info）
            ownerFollow: max(ownerFollow ?? 0, fallback.ownerFollow ?? 0) > 0 ? max(ownerFollow ?? 0, fallback.ownerFollow ?? 0) : (ownerFollow ?? fallback.ownerFollow))
    }
}

struct DYFollowMetadataCache {
    var ttl: TimeInterval
    private var storedAt: Date?
    private var items: [DYFollowMetadata] = []

    mutating func store(_ items: [DYFollowMetadata], now: Date) {
        guard !items.isEmpty else { return }
        self.items = items
        storedAt = now
    }

    func items(now: Date) -> [DYFollowMetadata]? {
        guard let storedAt, now.timeIntervalSince(storedAt) < ttl, !items.isEmpty else { return nil }
        return items
    }

    mutating func invalidate() {
        items = []
        storedAt = nil
    }
}

/// 关注直播元数据只属于当前这一次登录会话。代际由 `reload` 推进；未登录只下毒，避免界面反复重拉。
struct DYFollowSessionCache {
    private(set) var generation = 0
    private var cache: DYFollowMetadataCache
    private var listGeneration: Int?
    private(set) var listEpoch = 0
    private var roomKey: (webRid: String, generation: Int)?
    private var loggedOut = false

    init(ttl: TimeInterval) {
        cache = DYFollowMetadataCache(ttl: ttl)
    }

    mutating func invalidate() {
        generation += 1
        listEpoch += 1
        cache.invalidate()
        listGeneration = nil
        roomKey = nil
        loggedOut = false
    }

    func cachedItems(now: Date) -> [DYFollowMetadata]? {
        guard !loggedOut else { return nil }
        return cache.items(now: now)
    }

    /// 只有记录中的列表代际仍是这一代时才合并。新的列表请求换一个 epoch，未登录下毒不再挡住它。
    mutating func beginList(generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        if listGeneration == generation { return true }
        listGeneration = generation
        listEpoch += 1
        loggedOut = false
        return false
    }

    mutating func finishList(generation: Int) {
        if listGeneration == generation { listGeneration = nil }
    }

    mutating func store(items: [DYFollowMetadata], generation: Int, epoch: Int, now: Date) {
        guard accepts(generation: generation, epoch: epoch), !items.isEmpty else { return }
        cache.store(items, now: now)
    }

    mutating func noteNotLoggedIn(generation: Int, epoch: Int) {
        guard generation == self.generation, epoch == listEpoch else { return }
        cache.invalidate()
        loggedOut = true
    }

    /// 同一个 webRid 且仍是当前代际时才合并进房请求。
    mutating func beginRoom(webRid: String) -> Bool {
        if let roomKey, roomKey.webRid == webRid, roomKey.generation == generation { return true }
        roomKey = (webRid, generation)
        return false
    }

    mutating func finishRoom(webRid: String, generation: Int) {
        if roomKey?.webRid == webRid, roomKey?.generation == generation { roomKey = nil }
    }

    func accepts(generation: Int, epoch: Int) -> Bool {
        generation == self.generation && epoch == listEpoch && !loggedOut
    }
}

enum DYFollowLiveIdentity {
    /// 保留第一条。空 id 丢掉；非空 id 或非空 webRid 的后续重复丢掉。空 webRid 不互相合并。
    static func unique<T>(_ items: [T], id: KeyPath<T, String>, webRid: KeyPath<T, String>) -> [T] {
        var seenIDs = Set<String>()
        var seenRids = Set<String>()
        var kept: [T] = []
        for item in items {
            let itemID = item[keyPath: id]
            if itemID.isEmpty || seenIDs.contains(itemID) { continue }
            let rid = item[keyPath: webRid]
            if !rid.isEmpty, seenRids.contains(rid) { continue }
            seenIDs.insert(itemID)
            if !rid.isEmpty { seenRids.insert(rid) }
            kept.append(item)
        }
        return kept
    }
}

enum DYFollowAvatarPolicy {
    static func liveNow<Item>(stale: Bool, kind: DYFollowLiveKind, items: [Item]) -> [Item] {
        if stale || kind != .rooms { return [] }
        return items
    }
}

struct DYFollowSelection {
    private(set) var token = 0
    private(set) var roomID: String?
    private(set) var detailWebRids: [String] = []
    private(set) var resolvingID: String?

    mutating func begin(roomID: String, webRid: String, hasStream: Bool) -> Int {
        token += 1
        resolvingID = nil
        self.roomID = roomID
        if !hasStream, !webRid.isEmpty { detailWebRids.append(webRid) }
        return token
    }

    func isCurrent(roomID: String, token: Int) -> Bool {
        self.token == token && self.roomID == roomID
    }

    mutating func startResolving(roomID: String) {
        guard self.roomID == roomID else { return }
        resolvingID = roomID
    }

    mutating func complete(roomID: String, token: Int) -> Bool {
        guard isCurrent(roomID: roomID, token: token), resolvingID == roomID else { return false }
        resolvingID = nil
        return true
    }

    mutating func cancel() {
        token += 1
        roomID = nil
        resolvingID = nil
    }
}

enum DYFollowSelectionFailure: Equatable {
    case unavailable
    case requestFailed
    case decodeFailed

    var message: String {
        switch self {
        case .unavailable: "这个直播间暂时没有可播放的线路"
        case .requestFailed: "直播线路获取失败"
        case .decodeFailed: "直播数据无法解析"
        }
    }

    static func from(kind: DYFollowLiveKind, hasPlayableRoom: Bool) -> DYFollowSelectionFailure? {
        switch kind {
        case .rooms where hasPlayableRoom: return nil
        case .rooms, .filtered, .nobodyLive: return .unavailable
        case .requestFailed: return .requestFailed
        case .decodeFailed, .unexpectedShape: return .decodeFailed
        case .notLoggedIn: return nil
        }
    }
}

/// 直播预览页「分类 / 关注直播」的位置。只看导航下沿、安全区和内容边距。
struct DYLiveH264Upgrade<Room> {
    enum Next: Equatable {
        /// 直接播：不需要换，或已经试过（成功的版本由 `upgraded` 取）
        case play
        /// 还没问过进房接口：发请求，并先等一下
        case request
        /// 请求已在路上：继续等，不重复发
        case wait
    }

    /// 换好的 H.264 线路留多久。流地址本身约一周才过期，这里只防主播下播后还拿旧地址。
    static var successTTL: TimeInterval { 300 }
    /// 进房接口失败后多久再试（期间这间直接走原来的线路）
    static var failureTTL: TimeInterval { 60 }
    /// 播放前最多等进房接口多久；超时先播原来的线路，结果回来且还没出画再换成 FLV
    static var waitLimit: TimeInterval { 1.5 }

    private struct Entry { var room: Room?; var at: Date }
    private var done: [String: Entry] = [:]
    private var pending: Set<String> = []
    private var gaveUp: Set<String> = []

    /// 列表里这一间有没有必要换：已经有能播的 FLV 就不换；没有 web_rid 没法请求；连 HLS 都没有的交给关注解析流程。
    static func wanted(hasFLV: Bool, hasHLS: Bool, webRid: String) -> Bool {
        !hasFLV && hasHLS && !webRid.isEmpty
    }

    /// 有效期内换好的版本
    func upgraded(_ id: String, now: Date) -> Room? {
        guard let e = done[id], let room = e.room, now.timeIntervalSince(e.at) < Self.successTTL else { return nil }
        return room
    }

    func next(_ id: String, wanted: Bool, now: Date) -> Next {
        guard wanted else { return .play }
        if let e = done[id] {
            let ttl = e.room == nil ? Self.failureTTL : Self.successTTL
            if now.timeIntervalSince(e.at) < ttl { return .play }
        }
        if pending.contains(id) { return gaveUp.contains(id) ? .play : .wait }
        return .request
    }

    mutating func begin(_ id: String) {
        pending.insert(id)
        gaveUp.remove(id)
    }

    /// 等太久：这一轮先播原线路。返回 false = 这一间已经不在等了（结果已回或早放弃），调用方什么都不用做。
    mutating func giveUp(_ id: String) -> Bool {
        guard pending.contains(id) else { return false }
        return gaveUp.insert(id).inserted
    }

    mutating func finish(_ id: String, room: Room?, now: Date) {
        pending.remove(id)
        gaveUp.remove(id)
        done[id] = Entry(room: room, at: now)
        if done.count > 200 {
            done = done.filter { now.timeIntervalSince($0.value.at) < Self.successTTL }
        }
    }
}

/// 切台预加载用哪种方式（省电时不两路同时播）。
/// - full：下一间用第二个播放器一直静音播着，划过去零等待（耗电：多一路下载 + 一路解码）
/// - preview：下一间只播到第一帧、截一张图就停；划过去先显示这张真实画面，同时现连，出画后替换
/// 低电量模式、用流量、手机发热（serious 及以上）时自动用 preview，其余用 full。
enum DYLivePreloadMode: String, Equatable {
    case full, preview
}

enum DYLivePreloadPolicy {
    /// thermal 是 ProcessInfo.ThermalState.rawValue：0 正常 1 偏热 2 严重 3 危险
    static func mode(lowPower: Bool, cellular: Bool, thermal: Int) -> DYLivePreloadMode {
        lowPower || cellular || thermal >= 2 ? .preview : .full
    }
    /// full：停在一间这么久还没划，就不再让第二路白跑（一般几秒内就决定划不划）
    static var fullMaxSeconds: TimeInterval { 20 }
    /// preview：截到的画面多久内算新的；过了就再截一次（每次只播约 1 秒）
    static var previewFreshSeconds: TimeInterval { 20 }
    /// preview：划过去时这么旧的画面还拿来垫底（比封面强），更旧就用回封面
    static var previewShowSeconds: TimeInterval { 90 }
    /// preview：等第一帧最多这么久，等不到就停掉
    static var previewProbeSeconds: TimeInterval { 5 }
}

/// 进房接口回包里只取播放线路。FLV 只留网页 SDK 明确标成 H.264、非纯音频、未加密、URL 完全一致的
/// （与网页脚本 compatibleLiveFLV 同一口径）；房间不在播或回包不对返回 nil。
struct DYLiveEnterStreams: Equatable {
    var id: String
    var flv: [String: String]
    var hls: [String: String]
    var def: String?
    var likeCount: Int? = nil
    var viewers: String? = nil
    var totalViewers: String? = nil

    /// 回包里的房间状态：2 在播，4 已下播；回包不对返回 nil
    static func roomStatus(_ data: Data) -> Int? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (o["status_code"] as? Int) == 0,
              let room = ((o["data"] as? [String: Any])?["data"] as? [[String: Any]])?.first else { return nil }
        return (room["status"] as? NSNumber)?.intValue
    }

    static func parse(_ data: Data) -> DYLiveEnterStreams? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (o["status_code"] as? Int) == 0,
              let outer = o["data"] as? [String: Any],
              let room = (outer["data"] as? [[String: Any]])?.first,
              (room["status"] as? Int) == 2,
              let su = room["stream_url"] as? [String: Any] else { return nil }
        let id = (room["id_str"] as? String) ?? (room["id"] as? NSNumber)?.stringValue ?? ""
        guard !id.isEmpty else { return nil }
        let flvAll = su["flv_pull_url"] as? [String: String] ?? [:]
        var hls = su["hls_pull_url_map"] as? [String: String] ?? [:]
        func object(_ v: Any?) -> [String: Any]? {
            if let d = v as? [String: Any] { return d }
            guard let s = v as? String else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
        }
        var avc = Set<String>()
        let pull = (su["live_core_sdk_data"] as? [String: Any])?["pull_data"] as? [String: Any]
        for (name, group) in object(object(pull?["stream_data"])?["data"]) ?? [:] where name != "ao" {
            for case let stream as [String: Any] in (group as? [String: Any])?.values.map({ $0 }) ?? [] {
                guard let url = stream["flv"] as? String, !url.isEmpty,
                      (stream["enableEncryption"] as? Bool) != true,
                      let params = object(stream["sdk_params"]) else { continue }
                let codec = String(describing: params["VCodec"] ?? "").lowercased()
                let bitrate = (params["vbitrate"] as? NSNumber)?.doubleValue ?? Double(params["vbitrate"] as? String ?? "") ?? 0
                if (codec == "h264" || codec == "avc") && bitrate > 0 { avc.insert(url) }
            }
        }
        var flv = flvAll.filter { avc.contains($0.value) }
        // 原画档只出现在 SDK 数据里（flv_pull_url / hls_pull_url_map 最高到蓝光）；已有可播的 H.264 FLV 时才补上
        if !flv.isEmpty, let origin = (object(object(pull?["stream_data"])?["data"])?["origin"] as? [String: Any])?["main"] as? [String: Any],
           let url = origin["flv"] as? String, !url.isEmpty, (origin["enableEncryption"] as? Bool) != true,
           let params = object(origin["sdk_params"]) {
            let codec = String(describing: params["VCodec"] ?? "").lowercased()
            let bitrate = (params["vbitrate"] as? NSNumber)?.doubleValue ?? Double(params["vbitrate"] as? String ?? "") ?? 0
            if (codec == "h264" || codec == "avc") && bitrate > 0 {
                flv["ORIGION"] = url
                if let hlsURL = origin["hls"] as? String, !hlsURL.isEmpty { hls["ORIGION"] = hlsURL }
            }
        }
        let stats = room["stats"] as? [String: Any]
        // 精确到个：优先数字 user_count，「x万」的 user_count_str 只兜底
        let exact = (room["user_count"] as? NSNumber)?.intValue ?? (stats?["user_count"] as? NSNumber)?.intValue
        let viewers = exact.map { String($0) } ?? (stats?["user_count_str"] as? String) ?? (room["user_count_str"] as? String)
        return DYLiveEnterStreams(id: id, flv: flv, hls: hls,
                                  def: su["default_resolution"] as? String,
                                  likeCount: (room["like_count"] as? NSNumber)?.intValue,
                                  viewers: viewers?.isEmpty == false ? viewers : nil,
                                  totalViewers: (stats?["total_user_str"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }
}
