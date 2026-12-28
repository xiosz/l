// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WebKit

enum DYLogoutBlock {
    static let identifier = "dd-block-web-logout-v1"
    /// WebKit 内容规则：url-filter 是正则，JSON 里 `\\.` 即正则的字面点
    static let rules = #"[{"trigger":{"url-filter":"douyin\\.com/passport/web/logout"},"action":{"type":"block"}}]"#

    @MainActor private static var list: WKContentRuleList?
    @MainActor private static var waiting: [WeakController] = []
    private final class WeakController { weak var value: WKUserContentController?; init(_ v: WKUserContentController) { value = v } }

    /// App 启动就编译（有缓存时几毫秒），后台网页开页前基本已就绪
    @MainActor static func prepare() {
        guard list == nil else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { compiled, error in
            Task { @MainActor in
                guard let compiled else {
                    DYLiveModel.log("DDSESSION logout-block compile failed \(error?.localizedDescription ?? "-")")
                    return
                }
                list = compiled
                let pending = waiting.compactMap(\.value)
                waiting = []
                pending.forEach { $0.add(compiled) }
                DYLiveModel.log("DDSESSION logout-block ready late=\(pending.count)")
            }
        }
    }

    /// 后台网页的配置里挂上拦截；规则还没编译完就记下来，编译完补挂
    @MainActor static func install(in cfg: WKWebViewConfiguration) {
        if let list { cfg.userContentController.add(list); return }
        waiting.append(WeakController(cfg.userContentController))
        prepare()
    }
}
