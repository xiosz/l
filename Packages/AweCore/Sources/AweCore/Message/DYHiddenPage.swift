// SPDX-License-Identifier: GPL-3.0-only
// 看不见的官方网页：发私信、分享给好友都要借它的手。用到才开，闲下来就整个释放。
import UIKit
import WebKit

@MainActor
final class DYHiddenPage: NSObject, WKNavigationDelegate {
    /// 不在窗口里的 WKWebView 脚本会被限速，所以挂在主窗口一个 1×1 的透明小格子里
    private static let holder: UIView = {
        let v = UIView(frame: CGRect(x: -4, y: -4, width: 1, height: 1))
        v.isUserInteractionEnabled = false
        v.clipsToBounds = true
        v.alpha = 0.01
        v.accessibilityElementsHidden = true
        return v
    }()

    private(set) var web: WKWebView?
    private let scripts: [String]
    private let tag: String
    private let idleSeconds: Double
    private var release: Task<Void, Never>?
    private(set) var failed = false
    /// 建网页之前再加点自己的东西
    var configure: ((WKWebViewConfiguration) -> Void)?

    init(tag: String, scripts: [String] = [], idleSeconds: Double) {
        self.tag = tag
        self.scripts = scripts
        self.idleSeconds = idleSeconds
    }

    func open(_ url: URL) -> WKWebView? {
        keep()
        let w: WKWebView
        if let web { w = web } else {
            guard let window = Self.window() else { return nil }
            w = make()
            web = w
            if Self.holder.superview !== window { window.addSubview(Self.holder) }
            Self.holder.addSubview(w)
            DYLiveModel.log("DDPAGE \(tag) create")
        }
        if w.url?.path != url.path, !w.isLoading || failed {
            failed = false
            w.load(URLRequest(url: url))
        }
        return w
    }

    /// 正在用，别释放
    func keep() { release?.cancel(); release = nil }

    /// 用完了：过一会儿没人再用就关掉
    func rest() {
        release?.cancel()
        guard web != nil else { return }
        release = Task { [weak self, idleSeconds] in
            try? await Task.sleep(for: .seconds(idleSeconds))
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() {
        keep()
        guard let w = web else { return }
        w.navigationDelegate = nil
        w.stopLoading()
        w.removeFromSuperview()
        web = nil
        failed = false
        DYLiveModel.log("DDPAGE \(tag) release")
    }

    /// 抖音偶尔先给一页验证码
    func isCaptcha() async -> Bool {
        guard let web else { return false }
        return ((try? await web.evaluateJavaScript("document.title")) as? String ?? "").contains("验证码")
    }

    private func make() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = .all
        cfg.allowsInlineMediaPlayback = true
        cfg.allowsPictureInPictureMediaPlayback = false
        cfg.userContentController.addUserScript(WKUserScript(source: DouyinBridge.noMediaJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        for s in scripts { cfg.userContentController.addUserScript(WKUserScript(source: s, injectionTime: .atDocumentEnd, forMainFrameOnly: true)) }
        DYTrustLogin.install(in: cfg)
        DYLogoutBlock.install(in: cfg)
        configure?(cfg)
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 1200, height: 800), configuration: cfg)
        w.customUserAgent = DouyinWeb.userAgent
        w.navigationDelegate = self
        #if DEBUG
        w.isInspectable = true
        #endif
        return w
    }

    static func window() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { failed = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { close() }
    private func fail(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        failed = true
        DYLiveModel.log("DDPAGE \(tag) fail \((error as NSError).code)")
    }

    /// 网页里除了 http 之外的跳转（打开抖音 app 之类）一律不理
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let ok = ["http", "https", "about", "blob", "data"].contains(action.request.url?.scheme?.lowercased() ?? "")
        // +2：不交给系统按通用链接打开抖音
        decisionHandler(ok ? WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow : .cancel)
    }
}
