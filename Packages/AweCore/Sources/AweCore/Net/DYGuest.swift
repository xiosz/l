// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WebKit

/// 没登录、也没开过抖音网页时，共享 cookie 是空的，推荐接口会回空包。
/// 这里向抖音登记一次游客身份（网页首次打开时做的同一件事），之后一直沿用。
@MainActor
enum DYGuest {
    private static var task: Task<Void, Never>?

    static func reset() { task = nil }

    static func ensure() async {
        if let task { return await task.value }
        let t = Task { await register() }
        task = t
        await t.value
        // 没拿到就允许下次再试
        if (await DYNativeCookies.load().map["ttwid"] ?? "").isEmpty { task = nil }
    }

    private static func register() async {
        guard (await DYNativeCookies.load().map["ttwid"] ?? "").isEmpty else { return }
        async let ttwid = fetchTTWID()
        async let webid = fetchWebID()
        let (tt, web) = await (ttwid, webid)
        let store = WKWebsiteDataStore.default().httpCookieStore
        func put(_ name: String, _ value: String?) async {
            guard let value, !value.isEmpty, let c = HTTPCookie(properties: [
                .name: name, .value: value, .domain: ".douyin.com", .path: "/", .secure: "TRUE",
                .expires: Date(timeIntervalSinceNow: 86400 * 300)]) else { return }
            await store.setCookie(c)
        }
        await put("ttwid", tt)
        await put("webid", web)
        await put("s_v_web_id", DYNativeLogin.verifyFp())
        DYNativeCookies.invalidate()
        DYLiveModel.log("DDGUEST ttwid=\(tt != nil) webid=\(web != nil)")
    }

    private static func post(_ url: String, _ body: String) async -> (Data, HTTPURLResponse)? {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 8)
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        r.httpShouldHandleCookies = false
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(DouyinWeb.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), let h = resp as? HTTPURLResponse else { return nil }
        return (d, h)
    }

    private static func cookie(_ name: String, in h: HTTPURLResponse, url: URL) -> String? {
        let fields = Dictionary(h.allHeaderFields.map { ("\($0.key)", "\($0.value)") }, uniquingKeysWith: { a, _ in a })
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).first { $0.name == name }?.value
    }

    private static func fetchTTWID() async -> String? {
        let body = #"{"region":"cn","aid":6383,"needFid":false,"service":"www.douyin.com","migrate_info":{"ticket":"","source":"node"},"cbUrlProtocol":"https","union":true}"#
        guard let (_, h) = await post("https://ttwid.bytedance.com/ttwid/union/register/", body),
              let url = h.url else { return nil }
        return cookie("ttwid", in: h, url: url)
    }

    private static func fetchWebID() async -> String? {
        let body = #"{"app_id":6383,"url":"https://www.douyin.com/","user_agent":"\#(DouyinWeb.userAgent)","referer":"","user_unique_id":""}"#
        guard let (d, _) = await post("https://mcs.zijieapi.com/webid", body),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let id = o["web_id"] as? String, id.count >= 6 else { return nil }
        return id
    }
}
