// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WebKit

/// 真的退出：让抖音作废这台设备上的这次登录，别的设备不受影响。
/// 登出接口不管成没成都回 302，所以要拿旧凭据再问一次，抖音说过期了才算
@MainActor
enum DYLogout {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c, delegate: StaysPut(), delegateQueue: nil)
    }()

    static func revoke() async throws {
        for cookie in await logins() {
            let before = try await isExpired(cookie)
            let (_, r) = try await get("/passport/web/logout/", cookie)
            let dead = try await isExpired(cookie)
            DYLiveModel.log("DDSESSION 登出 http=\(r.statusCode) 登出前过期=\(before) 已作废=\(dead)")
            guard dead else { throw AweError.failed("退出失败，请重试") }
        }
    }

    /// 网页和原生请求各带一份 cookie，平时是同一次登录；不是同一次就两次都退
    private static func logins() async -> [String] {
        let web = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { ["www.douyin.com", ".www.douyin.com", "douyin.com", ".douyin.com"].contains($0.domain) && !$0.value.isEmpty }
        var out: [String] = [], seen = Set<String>()
        if let id = web.first(where: { $0.name == "sessionid" })?.value, seen.insert(id).inserted {
            out.append(web.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
        }
        if let id = DYCookieJar.shared.value("sessionid"), !id.isEmpty, seen.insert(id).inserted { out.append(DYCookieJar.shared.header) }
        return out
    }

    private static func isExpired(_ cookie: String) async throws -> Bool {
        let (d, _) = try await get("/passport/account/info/v2/", cookie)
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let message = o["message"] as? String else { throw AweError.failed("网络连接失败") }
        return message != "success"
    }

    private static func get(_ path: String, _ cookie: String) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: URL(string: DYPassport.host + path + "?aid=6383&account_sdk_source=web&language=zh")!)
        r.setValue(cookie, forHTTPHeaderField: "Cookie")
        r.setValue(DYPassport.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(DYPassport.host + "/", forHTTPHeaderField: "Referer")
        let (d, response) = try await session.data(for: r)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else { throw AweError.failed("网络连接失败") }
        return (d, http)
    }

    /// 登出后会跳回首页，不用跟过去
    private final class StaysPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}
