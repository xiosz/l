// SPDX-License-Identifier: GPL-3.0-only
// 核心代码从 DouDuo 拆出来后缺的几样小东西：只补上用得到的部分。
import AVFoundation
import Foundation

enum DouyinWeb {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
}

/// 抖音视频 CDN 要浏览器 UA + Referer，否则 403
enum DYMedia {
    static let headers = ["User-Agent": DouyinWeb.userAgent, "Referer": "https://www.douyin.com/"]
    static let liveHeaders = ["User-Agent": DouyinWeb.userAgent, "Referer": "https://live.douyin.com/"]
    static func asset(_ url: URL, live: Bool = false) -> AVURLAsset {
        AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": live ? liveHeaders : headers])
    }
}

/// 单个评论接口 code 8 只说明这次写入要求验证，不证明整个账号会话已失效。
struct DYLoginExpired: LocalizedError {
    var errorDescription: String? { "评论发送失败，请稍后再试" }
}

/// 不能把「结果未知」说成失败：抖音可能已经收下了
struct DYCommentUnconfirmed: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}


extension Notification.Name {
    /// 登录、退出或换号之后发
    static let aweSessionChanged = Notification.Name("awe.session.changed")
}
