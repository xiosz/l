// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import WebKit
import Combine

/// 登录态只看共享 cookie 里有没有 sessionid：不依赖签名页有没有加载好
enum DYLoginState {
    @MainActor static func sessionValue() async -> String? {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.first { $0.name == "sessionid" && $0.domain.hasSuffix("douyin.com") && !$0.value.isEmpty }?.value
    }
    @MainActor static func hasSession() async -> Bool { await sessionValue() != nil }
}

/// 抖音登录页的驱动：只做「替用户点网页上的按钮」，不自己调登录接口
@MainActor
final class DYLoginPage: NSObject, ObservableObject, WKNavigationDelegate {
    static let url = URL(string: "https://www.douyin.com/login_page?service=https%3A%2F%2Fwww.douyin.com")!

    @Published var qr: UIImage?
    @Published var qrStatus: String?
    /// 扫码走到哪一步。官方页扫完显示「需在某设备上进行确认」，确认后显示「正在登录...」
    enum Scan: Equatable { case none, scanned(device: String), confirmed }
    @Published var scan: Scan = .none
    /// 扫码那个账号的头像，官方页扫完就有
    @Published var face: URL?
    /// 扫了又在手机上取消了
    @Published var declined = false
    /// 正在换一张新码。旧的先留着，新的到了再替换
    @Published var refreshingQR = false
    @Published var message: String?
    @Published var busy = false
    @Published var countdown = 0
    @Published var loggedIn = false
    /// 已经登录上，正在等网页存登录信息
    @Published var savingTrust = false
    /// 网页弹了人机验证 / 二次验证：把网页那层露出来
    @Published var needsWeb = false

    private var loginClickedAt: Date?
    /// 打开登录页时已有的 sessionid。抖音那边过期的旧 cookie 不会自己消失——
    /// 只看「有没有」会把它当成已登录、登录页一打开就自己关掉。
    /// 所以只认「换了一个新的 sessionid」才是这次登录成功。
    private var baseline: String??

    let web: WKWebView
    private var poll: Timer?
    private var ready = false
    private var pending: [String] = []
    private var pageGeneration = 0

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()   // 跟签名页 / 网页版共用登录态
        DYTrustLogin.install(in: cfg)       // 登录成功后的「是否保存登录信息？」默认点「保存」
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 760), configuration: cfg)
        web.customUserAgent = DouyinWeb.userAgent
        super.init()
        web.navigationDelegate = self
        // cookie 一变就去看，不等下一次轮询
        CookieWatch.shared.page = self
        Task { @MainActor in
            let v = await DYLoginState.sessionValue()
            self.baseline = .some(v)
            DYLiveModel.log("DDAPPLOGIN baseline sessionid=\(v == nil ? "none" : "old")")
        }
        web.load(URLRequest(url: Self.url))
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    deinit { poll?.invalidate() }

    /// WebKit 不持有观察者，用一个常驻的来转，登录页随时可以走
    private final class CookieWatch: NSObject, WKHTTPCookieStoreObserver {
        static let shared = CookieWatch()
        weak var page: DYLoginPage?
        override init() {
            super.init()
            WKWebsiteDataStore.default().httpCookieStore.add(self)
        }
        func cookiesDidChange(in store: WKHTTPCookieStore) {
            Task { @MainActor [weak page] in
                guard let page, !page.loggedIn, await page.hasNewSession() else { return }
                await page.confirmLogin()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = webView.url?.path.hasPrefix("/login_page") == true
        DYLiveModel.log("DDAPPLOGIN page \(webView.url?.path ?? "-") ready=\(ready)")
        if ready { let p = pending; pending = []; p.forEach { run($0) } }
        // 网页登录成功会跳回 service（/jingxuan 等）：以前这里 ready=false 后轮询就停了，成功没人发现
        else { Task { await confirmLogin() } }
    }

    func sendCode(phone: String, area: String) {
        message = nil
        run(Self.js(fillPhone: phone, area: area) + #"""
        const send = find(/获取验证码|重新发送/);
        if (!send) return 'no-send';
        const r = send.getBoundingClientRect();
        send.dispatchEvent(new MouseEvent('mousedown', {bubbles: true, cancelable: true, view: window, clientX: r.x + 4, clientY: r.y + 4, button: 0}));
        return 'sent';
        """#, tag: "send")
    }

    func login(phone: String, area: String, code: String) {
        message = nil
        // 网页已经跳走（多半已登录）：不再往登录页塞点击，直接核对登录态
        guard ready else {
            message = "正在加载，请稍后再试"
            Task { await confirmLogin() }
            return
        }
        busy = true
        run(Self.js(fillPhone: phone, area: area) + #"""
        const ci = [...document.querySelectorAll('input')].find(i => /验证码/.test(i.placeholder || ''));
        if (!ci) return 'no-code-input';
        set(ci, "\#(code)");
        await new Promise(r => setTimeout(r, 300));
        const btn = [...document.querySelectorAll('div,button')].find(e => e.childElementCount === 0 && vis(e) && (e.innerText || '').trim() === '登录');
        if (!btn) return 'no-login';
        btn.click();
        return 'clicked';
        """#, tag: "login")
        loginClickedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.busy = false }
    }

    func showCodeTab() { run(Self.base + "const t = find(/^验证码登录$/); if (t) t.click(); return 'tab';", tag: "tab") }

    func returnToLogin() {
        pageGeneration += 1
        ready = false
        pending.removeAll()
        loginClickedAt = nil
        qr = nil; lastQR = nil; qrStatus = nil; refreshingQR = false
        scan = .none; face = nil; declined = false
        message = nil; busy = false; needsWeb = false
        web.load(URLRequest(url: Self.url))
    }

    func showQR(refresh: Bool = false) {
        loginClickedAt = nil
        if refresh {
            guard !refreshingQR else { return }
            // 网页只在码过期后才给刷新按钮，没过期时点了也不会换；重新打开登录页才一定是新的一张
            pageGeneration += 1
            let generation = pageGeneration
            ready = false
            pending.removeAll()
            qrStatus = nil; message = nil; refreshingQR = true
            scan = .none; face = nil; declined = false
            web.load(URLRequest(url: Self.url))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self, self.refreshingQR, generation == self.pageGeneration else { return }
                self.refreshingQR = false
                self.qrStatus = "二维码更新失败，请重试"
            }
        }
        run(Self.base + #"""
        const t = find(/^扫码登录$/); if (t) t.click();
        const again = find(/刷新|重新获取|点击刷新/); if (again) again.click();
        return 'qr';
        """#, tag: "qr")
    }

    /// 每秒读一次：登录态、二维码、倒计时、网页提示、有没有弹验证
    private func tick() {
        guard !loggedIn else { return }
        // 不管网页在哪一页，出现了新的 sessionid 就是登录成功
        Task { if await self.hasNewSession() { await self.confirmLogin() } }
        guard ready else { return }
        let generation = pageGeneration
        web.callAsyncJavaScript(Self.base + #"""
        const qrs = [...document.querySelectorAll('img')].filter(i => String(i.src).startsWith('data:image/png') && i.naturalWidth >= 100);
        const qrImg = qrs.filter(vis).pop() || qrs[0];
        const leaf = [...document.querySelectorAll('*')].filter(e => e.childElementCount === 0 && vis(e) && e.innerText && e.innerText.trim().length < 40).map(e => e.innerText.trim());
        const cd = leaf.map(t => (t.match(/^(\d+)s后重新发送$/) || [])[1]).find(Boolean);
        const tip = leaf.find(t => /错误|有误|频繁|失败|过期|不正确|格式|稍后|上限|异常|风险/.test(t));
        const qrTip = leaf.find(t => /扫码成功|已扫码|确认登录|已失效|二维码已过期|刷新/.test(t));
        const frames = [...document.querySelectorAll('iframe')].filter(f => { const r = f.getBoundingClientRect(); return r.width > 200 && r.height > 150; }).length;
        // 二次验证沿用网站当前页面，不切换到普通扫码登录。
        const verify = frames > 0 || leaf.some(t => /安全验证|身份验证|拖动|滑块|请完成验证|使用原设备扫码|选择其他验证方式|扫码验证|扫码确认|扫一扫验证/.test(t));
        const scanBox = document.getElementById('douyin_login_comp_scan_code_avatar_desc_id');
        const scanText = scanBox ? scanBox.textContent.trim() : (leaf.find(t => /^需在.+进行确认$|^正在登录/.test(t)) || '');
        const scanFace = scanBox && scanBox.parentElement !== document.body ? ((scanBox.parentElement.querySelector('img') || {}).src || '') : '';
        const scanPrompt = leaf.some(t => /请使用抖音.*扫|抖音App扫码/.test(t));
        return JSON.stringify({
          path: location.pathname,
          qr: qrImg ? qrImg.src : null, cd: cd ? Number(cd) : 0, tip: tip || null, qrTip: qrTip || null, verify, scanText, scanFace,
          dry: window.__ddDry || [], scanPrompt, cap: (window.__ddCap || []).splice(0), net: (window.__ddNet || []).splice(0),
          toast: leaf.filter(t => /验证码|频繁|失败|错误|稍后|风险|异常|上限|安全/.test(t)).slice(0, 4).join('|'),
          seen: leaf.slice(0, 60).join('|'),
          boxes: [...document.querySelectorAll('img,canvas,iframe')].filter(e => { const r = e.getBoundingClientRect(); return r.width > 100 && r.height > 100; })
                   .map(e => e.tagName + ':' + Math.round(e.getBoundingClientRect().width) + 'x' + Math.round(e.getBoundingClientRect().height) + ':' + String(e.src || '').slice(0, 40)).join(',')
        });
        """#, arguments: [:], in: nil, in: .page) { [weak self] r in
            guard let self, generation == self.pageGeneration, case .success(let v) = r, let s = v as? String,
                  let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            self.apply(j)
        }
    }

    private func apply(_ j: [String: Any]) {
        let path = j["path"] as? String ?? ""
        // 网页跳走了登录页（登录成功会回 service）：去核对是不是换了新 sessionid。
        // 不再看网页里 document.cookie 有没有 sessionid——过期的旧 cookie 也在，会误判成功、把登录页关掉
        if !path.isEmpty && !path.hasPrefix("/login_page") {
            Task { await self.confirmLogin() }
            return
        }
        if loginClickedAt != nil, let seen = j["seen"] as? String {
            let snap = seen + " ## " + (j["boxes"] as? String ?? "")
            if snap != lastSeen { lastSeen = snap; DYLiveModel.log("DDAPPLOGIN after-login path=\(path) " + String(snap.prefix(900))) }
        }
        countdown = j["cd"] as? Int ?? 0
        if let t = j["tip"] as? String, t != message {
            Task {
                if await self.hasNewSession() { await self.confirmLogin() }
                else { self.message = t; self.busy = false; DYLiveModel.log("DDAPPLOGIN tip " + t) }
            }
        }
        if !refreshingQR { qrStatus = j["qrTip"] as? String }
        read(scan: j["scanText"] as? String ?? "", face: j["scanFace"] as? String ?? "")
        let needsScanAfterSubmit = loginClickedAt != nil && (j["scanPrompt"] as? Bool) == true
        if !needsWeb, (j["verify"] as? Bool) == true || needsScanAfterSubmit { needsWeb = true; busy = false }
        if let src = j["qr"] as? String, src != lastQR,
           let b64 = src.split(separator: ",").last, let data = Data(base64Encoded: String(b64)),
           let img = UIImage(data: data) {
            lastQR = src
            qr = img
            refreshingQR = false
        }
    }
    private func read(scan text: String, face src: String) {
        // 确认之后网页会跳走，那句话会消失，这时不能退回去
        guard scan != .confirmed else { return }
        let now: Scan = text.hasPrefix("正在登录") ? .confirmed
            : text.hasPrefix("需在") ? .scanned(device: text.dropFirst(2).components(separatedBy: "上进行确认").first ?? "") : .none
        guard now != scan else { return }
        DYLiveModel.log("DDAPPLOGIN scan \(scan) -> \(now)")
        declined = scan != .none && now == .none
        scan = now
        if now == .none { face = nil } else if src.hasPrefix("http"), let u = URL(string: src) { face = u }
    }

    private var lastQR: String?
    private var lastDry = 0
    private var lastToast = ""
    private var lastSeen = ""

    /// cookie 里真有 sessionid 才算登录成功（网页跳转不一定代表登录了）
    /// 轮询和网页跳转会同时触发确认：同一时间只跑一份（以前两份并发，日志里确认/保存各记两遍）
    private var confirming = false
    private func confirmLogin() async {
        guard !loggedIn, !savingTrust, !confirming else { return }
        confirming = true
        defer { confirming = false }
        var ok = await hasNewSession()
        // 网页跳走时 cookie 可能晚一点才写进来：再等几轮
        if !ok, web.url?.path.hasPrefix("/login_page") != true {
            for _ in 0..<3 where !ok { try? await Task.sleep(for: .seconds(1)); ok = await hasNewSession() }
        }
        guard !loggedIn else { return }
        DYLiveModel.log("DDAPPLOGIN confirm newSession=\(ok) path=\(web.url?.path ?? "-")")
        if ok {
            poll?.invalidate()
            message = nil; busy = true
            if scan != .none { scan = .confirmed }
            // sessionid 先到，其余 cookie 跟着跳转一起到，稍等一下网页跳走
            for _ in 0..<8 where web.url?.path.hasPrefix("/login_page") == true { try? await Task.sleep(for: .milliseconds(200)) }
            // 网页登录成功：之前原生扫码留下的会话必须作废，后续请求才会按这次网页登录的 cookie / 签名走。
            // ⚠️ 原生扫码成功也会把 cookie 灌进网页（pushToWebKit），这里的隐藏登录页随即看到「新 sessionid」——
            // 那是原生会话本身，不能删：sessionid 跟罐里的一致就跳过
            let web = await DYLoginState.sessionValue()
            if web == nil || web != DYCookieJar.shared.value("sessionid") {
                DYCookieJar.dropNativeSession(reason: "web-login")
            }
            await finish()
        }
        else if web.url?.path.hasPrefix("/login_page") != true {
            // 跳走了但没登录上：回登录页，告诉用户再试
            busy = false
            message = "登录失败，请重新获取验证码"
            web.load(URLRequest(url: Self.url))
        }
    }

    /// 登录成功后网页会问要不要保存登录信息，等脚本替用户点完才算登录好（最多 7 秒）。
    /// 这几秒不能去开别的抖音网页：两张网页会各自生成一把设备密钥，之后写操作对不上，抖音会作废这次登录
    private func finish() async {
        poll?.invalidate()
        needsWeb = false
        savingTrust = true
        let clicked = await DYTrustLogin.waitClicked(in: web, seconds: 7)
        DYLiveModel.log("DDTRUST login-page clicked=\(clicked) path=\(web.url?.path ?? "-")")
        savingTrust = false
        busy = false
        loggedIn = true
        DYNativeCookies.invalidate()
        NotificationCenter.default.post(name: .aweSessionChanged, object: nil)
    }

    #if DEBUG
    /// 不真的登录，把官方页那两句话塞进网页里，走一遍完整流程
    func rehearse() {
        Task {
            func say(_ t: String) async {
                _ = try? await web.callAsyncJavaScript("let e = document.getElementById('douyin_login_comp_scan_code_avatar_desc_id'); if (!t) { if (e) e.remove(); return; } if (!e) { e = document.createElement('p'); e.id = 'douyin_login_comp_scan_code_avatar_desc_id'; document.body.appendChild(e); } e.textContent = t;", arguments: ["t": t], in: nil, contentWorld: .page)
            }
            while qr == nil { try? await Task.sleep(for: .seconds(0.5)) }
            for (text, wait) in [("", 4.0), ("需在iPhone 17 Pro上进行确认", 4), ("", 4), ("需在iPhone 17 Pro上进行确认", 4), ("正在登录...", 3)] {
                await say(text)
                try? await Task.sleep(for: .seconds(wait))
            }
            await finish()
        }
    }
    #endif

    private func hasNewSession() async -> Bool {
        let now = await DYLoginState.sessionValue()
        guard case .some(let base) = baseline else { return false }   // 还没记下打开时的值
        return now != nil && now != base
    }

    private func run(_ js: String, tag: String = "") {
        guard ready else { pending.append(js); return }
        web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { [weak self] r in
            if case .success(let v) = r {
                DYLiveModel.log("DDAPPLOGIN \(tag) -> \(String(describing: v ?? "nil"))")
                if (v as? String)?.hasPrefix("no-area") == true { self?.message = "区号切换失败，请重试"; self?.busy = false }
            }
            if case .failure(let e) = r { DYLiveModel.log("DDAPPLOGIN \(tag) err \(e.localizedDescription)") }
        }
    }

    private static let base = #"""
    const vis = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
    const find = re => [...document.querySelectorAll('span,div,a,p,button')].find(e => e.childElementCount === 0 && vis(e) && re.test((e.innerText || '').trim()));
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    const set = (i, v) => { i.focus(); setter.call(i, v); i.dispatchEvent(new Event('input', {bubbles: true})); i.dispatchEvent(new Event('change', {bubbles: true})); };
    // 区号是个下拉框，点开才有列表。选项只认 mousedown，click() 没用
    const setArea = async code => {
      const wait = ms => new Promise(r => setTimeout(r, ms));
      const box = document.querySelector('input[name="web-login-area-code-input"]');
      if (!box) return code === '+86' ? 'ok' : 'no-box';
      if (box.value === code) return 'ok';
      box.focus();
      let list = null;
      for (let n = 0; n < 3 && !list; n++) { box.click(); await wait(250); list = document.getElementById('select-ul'); }
      if (!list) return 'no-list';
      const item = [...list.children].find(e => e.getAttribute('data-itemvalue') === code);
      if (!item) return 'no-item';
      const r = item.getBoundingClientRect();
      item.dispatchEvent(new MouseEvent('mousedown', {bubbles: true, cancelable: true, view: window, clientX: r.x + 5, clientY: r.y + 5, button: 0}));
      await wait(250);
      return box.value === code ? 'ok' : 'kept ' + box.value;
    };

    """#

    private static func js(fillPhone phone: String, area: String) -> String {
        base + """
        { const t = find(/^验证码登录$/); if (t) t.click(); }
        await new Promise(r => setTimeout(r, 200));
        { const a = await setArea('\(area)'); if (a !== 'ok') return 'no-area ' + a; }
        const pi = [...document.querySelectorAll('input')].find(i => /手机号/.test(i.placeholder || ''));
        if (!pi) return 'no-phone-input';
        if (pi.value.replace(/\\s/g, '') !== '\(phone)') { set(pi, '\(phone)'); await new Promise(r => setTimeout(r, 300)); }

        """
    }
}
