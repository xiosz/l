// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 抖音 App 那边不要签名和登录的接口（瀑布流、同城）。不带账号信息
enum AppFeed {
    /// 随便生成的一串数字，存着一直用。每次都换的话，抖音每次都当成新机器，给的内容翻来覆去就那些
    private static let device: String = {
        let key = "awe.fall.device", d = UserDefaults.standard
        if let v = d.string(forKey: key) { return v }
        let v = String(Int64.random(in: 1_000_000_000_000_000...8_999_999_999_999_999))
        d.set(v, forKey: key)
        return v
    }()

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 12
        c.httpAdditionalHeaders = ["User-Agent": DouyinWeb.userAgent]
        return URLSession(configuration: c)
    }()

    /// round 从 1 开始，每次加一，拿到的基本都是没见过的
    static func get(_ path: String, round: Int, _ more: [String: String] = [:]) async throws -> (Data, URLResponse) {
        var c = URLComponents(string: "https://aweme.snssdk.com" + path)!
        c.queryItems = ["aid": "1128", "app_name": "aweme", "version_code": "416000", "device_platform": "iphone", "os_version": "26.0", "ac": "wifi",
                        "device_id": device, "count": "20", "pull_type": round == 1 ? "0" : "2", "refresh_index": String(round)]
            .merging(more) { $1 }.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let (data, r) = try await session.data(from: c.url!)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw DYError.blocked("HTTP \((r as? HTTPURLResponse)?.statusCode ?? 0)") }
        return (data, r)
    }

    /// 一次给得少，并着要几批，按顺序拼起来
    static func batches(_ rounds: ClosedRange<Int>, _ fetch: @escaping @Sendable (Int) async throws -> [DYAweme]) async throws -> [DYAweme] {
        try await withThrowingTaskGroup(of: (Int, [DYAweme]).self) { g in
            for r in rounds { g.addTask { (r, try await fetch(r)) } }
            var got: [Int: [DYAweme]] = [:], failure: Error?
            while let next = await g.nextResult() {
                switch next {
                case .success(let (r, items)): got[r] = items
                case .failure(let e): failure = e
                }
            }
            if got.isEmpty, let failure { throw failure }
            return rounds.flatMap { got[$0] ?? [] }
        }
    }
}

/// 同城：按城市代码给作品
enum NearbyFeed {
    @MainActor private static var round = 0

    static func posts(city: String) async throws -> [DYAweme] {
        let rounds = await MainActor.run { round += 2; return (round - 1)...round }
        return try await AppFeed.batches(rounds) { r in
            let (data, _) = try await AppFeed.get("/aweme/v1/nearby/feed/", round: r, ["city": city, "feed_style": "0"])
            // 字段和网页接口一样，用同一段脚本整理。直播和广告不要
            let body = """
            const list = (parse(raw) || {}).aweme_list || [];
            return JSON.stringify(list.filter(a => a && a.aweme_id && a.video && a.aweme_type !== 101 && !a.is_ads && !a.raw_ad_data).map(mapA));
            """
            guard let json = await DYNativeJS.shared.run(prelude: DouyinBridge.requestJS, body: body, args: ["raw": String(decoding: data, as: UTF8.self)], name: "nearby") else { throw DYError.bad("同城没有返回内容") }
            let items = try JSONDecoder().decode([DYAweme].self, from: Data(json.utf8))
            DYLiveModel.log("DDNEARBY round=\(r) city=\(city) 作品=\(items.count) \(data.count / 1024)KB")
            return items
        }
    }
}
