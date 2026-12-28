// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import UIKit
import WebKit

/// 看着登录别丢。
/// - 本机存一份登录快照（cookie、网页安全 SDK 的密钥、原生登录的票据），前台每 5 分钟更新一次，抖音会续期
/// - cookie 不是我们自己清掉却没了，用快照恢复，不打扰用户；网页系统偶尔会丢 cookie
/// - 某个操作报「未登录」时，先问一次自己的资料再下结论：抖音拦下一次操作也会这么报，登录其实还在
@MainActor
final class SessionKeeper: NSObject, WKHTTPCookieStoreObserver {
    static let shared = SessionKeeper()
    /// 我们自己在退出、登录，这期间 cookie 变了不算丢
    var isOurs = false
    private var last: String?
    private var lastRestore = Date.distantPast
    private var timer: Task<Void, Never>?

    /// 启动时调用，返回时 cookie 已经是能用的了
    func start() async {
        last = await DYLoginState.sessionValue()
        if last == nil, Vault.read() != nil { _ = await restore(why: "启动时没有 cookie") }
        WKWebsiteDataStore.default().httpCookieStore.add(self)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                if UIApplication.shared.applicationState == .active { await self?.save() }
            }
        }
    }

    nonisolated func cookiesDidChange(in store: WKHTTPCookieStore) { Task { @MainActor in await self.check() } }

    private func check() async {
        let now = await DYLoginState.sessionValue(), before = last
        last = now
        guard before != nil, now == nil, !isOurs else { return }
        DYLiveModel.log("DDSESSION cookie 不见了，不是我们清的")
        if await restore(why: "cookie 丢失") { return }
        NotificationCenter.default.post(name: .aweSessionChanged, object: nil)
    }

    // MARK: 快照

    private struct Snapshot: Codable {
        var cookies: [[String: String]]
        var web: [String: String]
        var jar: [String: String]?
        var ticket: Data?
        var key: String?
    }

    /// 登录好了、以及之后隔一阵调一次
    func save() async {
        guard !isOurs else { return }
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter { Self.isDouyin($0.domain) }
        guard let session = cookies.first(where: { $0.name == "sessionid" && !$0.value.isEmpty })?.value else { return }
        var s = Snapshot(cookies: cookies.map(Self.pack), web: [:])
        if let web = AweClient.shared.bridge.webIfLoaded, web.url?.host == "www.douyin.com",
           let raw = try? await web.callAsyncJavaScript("""
           const out = {};
           for (const k of Object.keys(localStorage)) if (k.startsWith('security-sdk/')) out[k] = localStorage.getItem(k);
           return out;
           """, contentWorld: .page) as? [String: Any] { s.web = raw.compactMapValues { $0 as? String } }
        // 网页没开着就沿用上次存的，不能拿空的冲掉
        if s.web.isEmpty, let old = Self.load(), old.cookies.contains(where: { $0["name"] == "sessionid" && $0["value"] == session }) { s.web = old.web }
        if let n = DYNativeTicket.exportState(), DYCookieJar.shared.value("sessionid") == session {
            s.jar = DYCookieJar.shared.cookies
            s.ticket = n.ticket
            s.key = n.key
        }
        guard let d = try? JSONEncoder().encode(s) else { return }
        Vault.write(d)
        DYLiveModel.log("DDSESSION 快照 cookie=\(cookies.count) 密钥=\(s.web.count) 原生=\(s.ticket != nil)")
    }

    func forget() { Vault.delete() }

    /// 现在这份登录，写成看得懂的 JSON
    func export() async throws -> URL {
        await save()
        guard let d = Vault.read(), let o = try? JSONSerialization.jsonObject(with: d) else { throw AweError.needsLogin }
        // 上次没分享成留下的
        for old in (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent.hasPrefix("Awe_login_") { try? FileManager.default.removeItem(at: old) }
        let url = URL.temporaryDirectory.appending(path: "Awe_login_\(Int(Date.now.timeIntervalSince1970)).json")
        try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    private static func load() -> Snapshot? { Vault.read().flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } }

    private func restore(why: String) async -> Bool {
        // 刚恢复过又丢，说明这份已经不能用了
        guard Date.now.timeIntervalSince(lastRestore) > 600, let s = Self.load() else { return false }
        lastRestore = .now
        await apply(s)
        DYLiveModel.log("DDSESSION 恢复（\(why)）\(last == nil ? "失败" : "成功")")
        return last != nil
    }

    /// 换上导出的那份登录。抖音还认不认由外面读一次资料来看
    func use(_ data: Data) async throws {
        guard data.count < 1_000_000, var s = try? JSONDecoder().decode(Snapshot.self, from: data) else { throw AweError.failed("无法读取凭据") }
        // 文件是外面来的，只收抖音自己的那几样
        s.cookies = s.cookies.filter { Self.isDouyin($0["domain"] ?? "") && !($0["value"] ?? "").contains(where: \.isNewline) }
        s.web = s.web.filter { $0.key.hasPrefix("security-sdk/") }
        guard s.cookies.contains(where: { $0["name"] == "sessionid" && !($0["value"] ?? "").isEmpty }), let clean = try? JSONEncoder().encode(s) else { throw AweError.failed("无法读取凭据") }
        isOurs = true
        defer { Task { try? await Task.sleep(for: .seconds(2)); isOurs = false } }
        DYCookieJar.dropNativeSession(reason: "import")
        await apply(s)
        Vault.write(clean)
        DYLiveModel.log("DDSESSION 导入\(last == nil ? "失败" : "成功")")
        guard last != nil else { throw AweError.failed("导入失败，请重试") }
    }

    private func apply(_ s: Snapshot) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in s.cookies.compactMap(Self.unpack) { await store.setCookie(c) }
        if let jar = s.jar, let ticket = s.ticket, let key = s.key {
            DYCookieJar.shared.replaceAll(jar)
            DYNativeTicket.importState(ticket: ticket, key: key)
            DYTicketStore.invalidate()
        }
        if !s.web.isEmpty { _ = await StorageWriter().write(s.web) }
        DYNativeCookies.invalidate()
        last = await DYLoginState.sessionValue()
    }

    private static func isDouyin(_ domain: String) -> Bool {
        let d = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ["douyin.com", "iesdouyin.com", "amemv.com", "snssdk.com"].contains { d == $0 || d.hasSuffix("." + $0) }
    }

    private static func pack(_ c: HTTPCookie) -> [String: String] {
        var p = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path]
        if c.isSecure { p["secure"] = "1" }
        if c.isHTTPOnly { p["http"] = "1" }
        if let e = c.expiresDate { p["expires"] = String(e.timeIntervalSince1970) }
        if let s = c.sameSitePolicy?.rawValue { p["site"] = s }
        return p
    }

    private static func unpack(_ p: [String: String]) -> HTTPCookie? {
        var o: [HTTPCookiePropertyKey: Any] = [.name: p["name"] ?? "", .value: p["value"] ?? "", .domain: p["domain"] ?? "", .path: p["path"] ?? "/"]
        if p["secure"] != nil { o[.secure] = "TRUE" }
        if p["http"] != nil { o[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        if let e = p["expires"].flatMap(Double.init) { o[.expires] = Date(timeIntervalSince1970: e) }
        if let s = p["site"] { o[.sameSitePolicy] = s }
        return HTTPCookie(properties: o)
    }
}

/// 把安全 SDK 的密钥写回 www.douyin.com 的存储。用一张不联网的空白页写，免得抖音的脚本同时又生成一把新的
@MainActor
private final class StorageWriter: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Bool, Never>?

    func write(_ entries: [String: String]) async -> Bool {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        web.navigationDelegate = self
        defer { web.navigationDelegate = nil }
        let ok = await withCheckedContinuation { c in
            loaded = c
            web.loadHTMLString("<!doctype html><title></title>", baseURL: URL(string: "https://www.douyin.com/")!)
            Task { try? await Task.sleep(for: .seconds(5)); self.finish(false) }
        }
        guard ok else { return false }
        return (try? await web.callAsyncJavaScript("""
        for (const k of Object.keys(localStorage)) if (k.startsWith('security-sdk/')) localStorage.removeItem(k);
        for (const [k, v] of Object.entries(entries)) localStorage.setItem(k, v);
        """, arguments: ["entries": entries], contentWorld: .page)) != nil
    }

    private func finish(_ ok: Bool) { loaded?.resume(returning: ok); loaded = nil }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { finish(true) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { finish(false) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { finish(false) }
}
