// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

enum DYSearchTab: String, CaseIterable, Identifiable {
    case general = "综合", video = "视频", user = "用户", live = "直播"
    var id: String { rawValue }
}

struct DYSearchUser: Decodable, Identifiable, Hashable {
    let name: String
    let avatar: String?
    let secUid: String
    let uid: String
    let uniqueId: String
    let followers: Int
    let followersText: String
    let signature: String
    let verify: String
    let liveRoomID: String
    var id: String { secUid.isEmpty ? uid : secUid }
    var author: DYAweme.Author { .init(name: name, avatar: avatar, secUid: secUid.isEmpty ? nil : secUid, uid: uid.isEmpty ? nil : uid) }
}

/// 用户 / 直播两个分类的分页列表（视频类复用 DYPagedModel）
@MainActor
final class DYSearchPager<T: Identifiable>: ObservableObject {
    @Published var items: [T] = []
    @Published var loading = false
    @Published var error: String?
    @Published var hasMore = true
    private var cursor = "0"
    private let fetch: (String) async throws -> (items: [T], cursor: String, hasMore: Bool)
    init(fetch: @escaping (String) async throws -> (items: [T], cursor: String, hasMore: Bool)) { self.fetch = fetch }

    func loadMore() async {
        guard !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await fetch(cursor)
            let seen = Set(items.map { "\($0.id)" })
            items.append(contentsOf: r.items.filter { !seen.contains("\($0.id)") })
            hasMore = r.hasMore && !r.items.isEmpty && r.cursor != cursor
            cursor = r.cursor
            error = nil
        } catch {
            self.error = error.localizedDescription
            hasMore = false
        }
    }
}

struct DYSearchDiag: Decodable { let nil_: String?; let keys: String?; let len: Int?; let vc: Bool?
    enum CodingKeys: String, CodingKey { case nil_ = "nil", keys, len, vc }
    var text: String { "nil=\(nil_ ?? "-") len=\(len ?? -1) vc=\(vc == true ? 1 : 0) keys=\(keys ?? "-")" }
}
private struct DYSearchGeneralPage: Decodable {
    let status: Int; let code: Int?; let msg: String?; var diag: DYSearchDiag? = nil
    let items: [DYAweme]; let users: [DYSearchUser]; let guide: [String]
    let cursor: String; let hasMore: Bool
}
private struct DYSearchUserPage: Decodable { let status: Int; let code: Int?; let msg: String?; var diag: DYSearchDiag? = nil; let items: [DYSearchUser]; let cursor: String; let hasMore: Bool }
private struct DYSearchLivePage: Decodable { let status: Int; let code: Int?; let msg: String?; var diag: DYSearchDiag? = nil; let items: [DYLiveRoom]; let cursor: String; let hasMore: Bool }


/// 搜索请求节流：抖音对同一账号短时间内连发搜索会回 verify_check（要求验证、结果为空），
/// 实测几秒后自己恢复。这里把搜索请求排队、两次之间至少隔 1.2 秒，同一请求并发时只发一次；
/// 碰到 verify_check 按 3 秒、6 秒各等一次再试，不做任何验证绕过。
@MainActor
enum DYSearchGate {
    private static var nextSlot = Date.distantPast
    private static var inflight: [String: Task<Data, Error>] = [:]
    static let spacing: TimeInterval = 1.2

    static func isThrottled(_ d: Data) -> Bool {
        guard let s = String(data: d.prefix(4000), encoding: .utf8) else { return false }
        return s.contains("\"nil\":\"verify_check\"") || s.contains("DIAG nil=verify_check")
    }

    /// 抖音网页搜索接口不给游客用（未登录一律回 2483「请先登录」，用户/直播分类还会被拖到超时）：
    /// 本地没有 sessionid 就不发请求，三个分类都直接给同一句登录提示。
    static let loginRequiredMessage = "抖音未登录：搜索需要先登录，请在「我的」中登录后重试"

    static func fetch(key: String, _ op: @escaping @MainActor () async throws -> Data) async throws -> Data {
        if let t = inflight[key] { return try await t.value }
        if !(await DYLoginState.hasSession()) {
            DYLiveModel.log("DDSEARCH skip no-sessionid key=\(key.prefix(24))")
            throw DYError.bad(loginRequiredMessage)
        }
        let t = Task { @MainActor () throws -> Data in
            var last = Data()
            for (attempt, backoff) in [0.0].enumerated() {
                let slot = max(Date(), nextSlot).addingTimeInterval(backoff)
                nextSlot = slot.addingTimeInterval(spacing)
                let wait = slot.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                last = try await op()
                if !isThrottled(last) {
                    if attempt > 0 { DYLiveModel.log("DDSEARCH throttle-recovered attempt=\(attempt)") }
                    return last
                }
                DYLiveModel.log("DDSEARCH throttled attempt=\(attempt) key=\(key.prefix(24))")
            }
            throw DYError.bad("搜索失败，请稍后再试")
        }
        inflight[key] = t
        defer { inflight[key] = nil }
        return try await t.value
    }
}

extension DouyinBridge {
    /// 搜索类接口抖音额外校验浏览器页面环境，这几段脚本只在隐藏网页里跑（DYNativeJS.isPageOnly）
    private static let searchUserMap = #"""
    const uumap = u => u ? ({ name: u.nickname || '', avatar: first(u.avatar_thumb) || first(u.avatar_medium) || first(u.avatar_larger),
      secUid: u.sec_uid || '', uid: u.uid ? String(u.uid) : '', uniqueId: u.unique_id || u.short_id || '',
      followers: u.follower_count || 0, followersText: u.follower_count_str || '', signature: u.signature || '',
      verify: u.custom_verify || u.enterprise_verify_reason || '', liveRoomID: u.room_id_str || (u.room_id ? String(u.room_id) : '') }) : null;
    // 翻页游标「offset|search_id」：第二页起必须带第一页的 search_id（= log_pb.impr_id），网页版翻页就是这么带的；
    // 不带会被当成爬虫回 verify_check，并连累同账号后续几次搜索（真机实测）
    const [off, sid] = String(cursor || '0').split('|');
    const sq = (channel, extra) => q(Object.assign({ search_channel: channel, keyword: kw, search_source: off === '0' ? 'normal_search' : 'normal_search',
      query_correct_type: '1', is_filter_search: '0', from_group_id: '', offset: off, count: off === '0' ? '20' : '10',
      need_filter_settings: off === '0' ? '1' : '0', list_type: 'single' }, sid ? { search_id: sid } : {}, extra || {}));
    const nextCur = d => String(d.cursor ?? 0) + '|' + (sid || (d.log_pb && d.log_pb.impr_id) || (d.extra && d.extra.logid) || '');
    const okA = a => a && (a.video || a.images) && !a.is_ads;
    const diag = (r, d) => ({ nil: (d.search_nil_info && (d.search_nil_info.search_nil_type || d.search_nil_info.search_nil_item)) || null,
      keys: Object.keys(d).slice(0, 10).join('|'), len: (r.t || '').length, vc: !!(r.h && /bdturing/i.test(String(r.h))) });
    """#

    static let searchGeneralJS = searchUserMap + #"""
    const r = await req('GET', '/aweme/v1/web/general/search/single/?' + sq('aweme_general'));
    const d = parse(r.t) || {};
    const data = Array.isArray(d.data) ? d.data : [];
    const items = data.filter(x => x && x.type === 1 && okA(x.aweme_info)).map(x => mapA(x.aweme_info));
    const users = data.filter(x => x && x.type === 4).flatMap(x => (x.user_list || []).map(u => uumap(u && u.user_info))).filter(Boolean);
    const guide = (d.guide_search_words || []).map(w => w && w.word).filter(w => typeof w === 'string' && w);
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null, diag: diag(r, d), items, users, guide, cursor: nextCur(d), hasMore: !!d.has_more });
    """#

    static let searchUserJS = searchUserMap + #"""
    const r = await req('GET', '/aweme/v1/web/discover/search/?' + sq('aweme_user_web'));
    const d = parse(r.t) || {};
    const items = (d.user_list || []).map(u => uumap(u && u.user_info)).filter(Boolean);
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null, diag: diag(r, d), items, cursor: nextCur(d), hasMore: !!d.has_more });
    """#

    static let searchLiveJS = searchUserMap + #"""
    const r = await req('GET', '/aweme/v1/web/live/search/?' + sq('aweme_live'));
    const d = parse(r.t) || {};
    const items = (d.data || []).map(x => x && x.lives).filter(Boolean).map(l => {
      const room = typeof l.rawdata === 'string' ? parse(l.rawdata) : l.rawdata;
      if (!room) return null;
      const su = room.stream_url || {}, o = room.owner || {};
      return { id: String(room.id_str || room.id || ''), webRid: String(o.web_rid || ''), title: room.title || '',
        owner: o.nickname || '', avatar: first(o.avatar_thumb), cover: first(room.cover), ownerSec: o.sec_uid || null,
        ownerUID: o.id_str || (o.id ? String(o.id) : null), ownerFollow: (o.follow_info && o.follow_info.follow_status) || 0,
        viewers: (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.user_count ? String(room.user_count) : '') || (room.stats && room.stats.user_count ? String(room.stats.user_count) : '') || (room.stats && room.stats.user_count_str) || room.user_count_str || '',
        hls: su.hls_pull_url_map || {}, flv: compatibleLiveFLV(su), portrait: su.stream_orientation !== 2, def: su.default_resolution || null };
    }).filter(x => x && x.id && (Object.keys(x.hls).length || Object.keys(x.flv).length));
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null, diag: diag(r, d), items, cursor: nextCur(d), hasMore: !!d.has_more });
    """#

    private static func searchError(status: Int, code: Int?, msg: String?) -> Error? {
        if code == 8 || code == 2483 || (msg ?? "").contains("未登录") { return DYError.bad(DYSearchGate.loginRequiredMessage) }
        if status < 0 { return DYError.bad("搜索连接失败，请稍后重试") }
        if status != 200 { return DYError.blocked("HTTP \(status)") }
        if let code, code != 0 { return DYError.bad(msg.flatMap { $0.isEmpty ? nil : $0 } ?? "搜索暂不可用（\(code)）") }
        return nil
    }

    func searchGeneral(_ kw: String, offset: String) async throws -> (items: [DYAweme], users: [DYSearchUser], guide: [String], cursor: String, hasMore: Bool) {
        let t0 = Date()
        let d = try await DYSearchGate.fetch(key: "general|\(kw)|\(offset)") { [self] in try await self.call(Self.searchGeneralJS, args: ["kw": kw, "cursor": offset]) }
        let p = try JSONDecoder().decode(DYSearchGeneralPage.self, from: d)
        DYLiveModel.log("DDSEARCH tab=general off=\(offset.split(separator: "|").first ?? "") http=\(p.status) code=\(p.code.map(String.init) ?? "-") n=\(p.items.count) users=\(p.users.count) guide=\(p.guide.count) ms=\(Int(Date().timeIntervalSince(t0) * 1000)) \(p.diag?.text ?? "")")
        if let e = Self.searchError(status: p.status, code: p.code, msg: p.msg) { throw e }
        return (p.items, p.users, p.guide, p.cursor, p.hasMore)
    }

    func searchUsers(_ kw: String, offset: String) async throws -> (items: [DYSearchUser], cursor: String, hasMore: Bool) {
        let d = try await DYSearchGate.fetch(key: "user|\(kw)|\(offset)") { [self] in try await self.call(Self.searchUserJS, args: ["kw": kw, "cursor": offset]) }
        let p = try JSONDecoder().decode(DYSearchUserPage.self, from: d)
        DYLiveModel.log("DDSEARCH tab=user off=\(offset.split(separator: "|").first ?? "") http=\(p.status) code=\(p.code.map(String.init) ?? "-") n=\(p.items.count) \(p.diag?.text ?? "")")
        if let e = Self.searchError(status: p.status, code: p.code, msg: p.msg) { throw e }
        return (p.items, p.cursor, p.hasMore)
    }

    /// 只有昵称和 uid、没有 sec_uid 的作者（作品被隐藏时的分享卡片）：按昵称搜一次，用 uid 核对后补上 sec_uid
    func resolveAuthorSec(_ author: DYAweme.Author) async -> DYAweme.Author? {
        guard let uid = author.uid, !uid.isEmpty, !author.name.isEmpty,
              let page = try? await searchUsers(author.name, offset: "0"),
              let hit = page.items.first(where: { $0.uid == uid && !$0.secUid.isEmpty }) else { return nil }
        return DYAweme.Author(name: author.name, avatar: hit.avatar ?? author.avatar, secUid: hit.secUid, uid: uid)
    }

    func searchLive(_ kw: String, offset: String) async throws -> (items: [DYLiveRoom], cursor: String, hasMore: Bool) {
        let d = try await DYSearchGate.fetch(key: "live|\(kw)|\(offset)") { [self] in try await self.call(Self.searchLiveJS, args: ["kw": kw, "cursor": offset]) }
        let p = try JSONDecoder().decode(DYSearchLivePage.self, from: d)
        DYLiveModel.log("DDSEARCH tab=live off=\(offset.split(separator: "|").first ?? "") http=\(p.status) code=\(p.code.map(String.init) ?? "-") n=\(p.items.count) \(p.diag?.text ?? "")")
        if let e = Self.searchError(status: p.status, code: p.code, msg: p.msg) { throw e }
        return (p.items, p.cursor, p.hasMore)
    }
}
