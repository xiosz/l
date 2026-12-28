// SPDX-License-Identifier: GPL-3.0-only
// 把作品分享给好友：在看不见的作品页里用官方分享框发送，以官方回执为准。
import Foundation
import WebKit

@MainActor
enum DYSharePage {
    private static let page = DYHiddenPage(tag: "share", scripts: [DYWebScripts.shareBridge], idleSeconds: 45)
    /// 结果没确认的不许再发，免得对方收到两遍
    private static var unconfirmed = Set<String>()
    private static var busy = false

    static func reset() { page.close(); unconfirmed = [] }

    /// recipient：`1|对方uid` 或 `2|群会话id`
    static func send(_ url: URL, to recipient: String, note: String) async throws {
        let work = url.lastPathComponent, once = work + "|" + recipient
        guard !unconfirmed.contains(once) else { throw AweError.failed("可能已发送，请到消息中查看") }
        guard !busy else { throw AweError.failed("正在发送，请稍候") }
        busy = true
        defer { busy = false; page.rest() }
        guard let web = page.open(url) else { throw AweError.failed("发送失败，请稍后重试") }
        try await ready(web, url: url, work: work)
        let t0 = Date()
        var state = "unconfirmed"
        if let raw = try? await web.callAsyncJavaScript("return JSON.stringify(await window.__ddNativeForward.send(expected, recipient, note));",
                                                        arguments: ["expected": work, "recipient": recipient, "note": note], contentWorld: .page) as? String,
           let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String] {
            state = o["state"] == "sent" && o["source"] != "callback" ? "unconfirmed" : o["state"] ?? "unconfirmed"
        }
        // 分享框发完和网页发私信一样会换 sessionid，作废原生 cookie，免得接着轮询用旧的被判 session 异常
        DYNativeCookies.invalidate()
        DYLiveModel.log("DDFORWARD send=\(state) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        if ["unconfirmed", "note-rejected", "note-unconfirmed"].contains(state) { unconfirmed.insert(once) }
        switch state {
        case "sent": return
        case "note-unavailable": throw AweError.failed("暂时无法附带留言")
        case "note-rejected": throw AweError.failed("视频已发送，留言发送失败")
        case "note-unconfirmed": throw AweError.failed("视频已发送，留言可能未送达")
        case "rejected": throw AweError.failed("分享失败，请稍后重试")
        case "missing-recipient": throw AweError.failed("暂时无法分享给对方")
        case "login": throw AweError.needsLogin
        case "not-ready", "wrong-work", "empty": throw AweError.failed("发送失败，请稍后重试")
        default: throw AweError.failed("可能已发送，请到消息中查看")
        }
    }

    /// 等分享框里的联系人出来
    private static func ready(_ web: WKWebView, url: URL, work: String) async throws {
        var asked = false
        for round in 0..<100 {
            if page.failed || page.web !== web { throw AweError.failed("网络连接失败") }
            if web.url?.lastPathComponent == work,
               let raw = try? await web.evaluateJavaScript(DYWebScripts.openSharePanel) as? String,
               let state = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String])?["state"] {
                if state == "login" { throw AweError.needsLogin }
                if state == "ready",
                   let s = try? await web.callAsyncJavaScript("return window.__ddNativeForward.read(expected).state;", arguments: ["expected": work], contentWorld: .page) as? String,
                   s == "ready" { return }
                if state == "loading", round % 4 == 3, !asked, await page.isCaptcha() {
                    asked = true
                    let ok = await DYCaptchaPage.run(url: url, reason: "分享给好友") {
                        web.reload()
                        try? await Task.sleep(for: .seconds(3))
                        return await !page.isCaptcha()
                    }
                    if !ok { throw AweError.failed("请先完成安全验证") }
                }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        throw AweError.failed("发送失败，请稍后重试")
    }
}
