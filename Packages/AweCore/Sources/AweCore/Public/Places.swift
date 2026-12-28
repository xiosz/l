// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 作品的发布城市。作品数据里带的是 6 位行政区划代码，查表得到城市名；
/// 网页接口没给代码时，用作品 ID 匿名问一次抖音 app 的接口（不带登录信息），结果存本机
public enum Places {
    /// 现在就能给出的城市，没有就是空
    public static func known(_ post: Post) -> String? {
        name(post.raw.publicationCityCode, post.raw.publicationCountry)
            ?? DYPublicationRegionClient.shared.cached(post.id).flatMap { name($0.city, $0.country) }
    }

    public static func find(_ post: Post) async -> String? {
        if let p = known(post) { return p }
        guard post.live == nil else { return nil }
        let r = await DYPublicationRegionClient.shared.lookup(post.id)
        return name(r.city, r.country)
    }

    /// 后面两条先查好，划到时直接有
    public static func prepare(_ posts: [Post]) {
        let ids = posts.prefix(2).filter { $0.live == nil && known($0) == nil }.map(\.id)
        guard !ids.isEmpty else { return }
        Task(priority: .utility) { await DYPublicationRegionClient.shared.prefetch(ids) }
    }

    private static func name(_ code: String?, _ country: String?) -> String? {
        // 表里是「广东·广州市」，显示成「广东·广州」；直辖市就是「北京」
        DYPublicationRegion.name(for: code, country: country).map(short)
    }

    static func short(_ name: String) -> String {
        var n = name
        for long in ["维吾尔自治区", "壮族自治区", "回族自治区", "自治区", "特别行政区"] { n = n.replacingOccurrences(of: long, with: "") }
        return n.count > 2 && n.hasSuffix("市") ? String(n.dropLast()) : n
    }
}

/// 一个城市，同城流按它取
public struct City: Codable, Hashable, Identifiable, Sendable {
    public let code: String
    /// 深圳
    public let name: String
    /// 广东，直辖市为空
    public let province: String
    public var id: String { code }

    /// 地级市和直辖市，按行政区划代码排
    public static let all: [City] = DYPublicationRegion.names.compactMap { code, full in
        guard code.hasSuffix("00") else { return nil }
        let parts = Places.short(full).split(separator: "·").map(String.init)
        if parts.count == 2 { return City(code: code, name: parts[1], province: parts[0]) }
        // 省和自治区本身不算城市
        return code.hasSuffix("0000") && (full.hasSuffix("市") || full.hasSuffix("特别行政区") || code == "710000") ? City(code: code, name: parts[0], province: "") : nil
    }.sorted { $0.code < $1.code }

    /// 系统给的城市名（深圳市、大理白族自治州）对到表里
    public init?(named name: String) {
        guard !name.isEmpty, let hit = Self.all.first(where: { name.hasPrefix($0.name) || $0.name.hasPrefix(name) }) else { return nil }
        self = hit
    }

    private init(code: String, name: String, province: String) { self.code = code; self.name = name; self.province = province }
}
