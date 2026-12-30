// SPDX-License-Identifier: GPL-3.0-only
import Combine
import UIKit
import WebKit

/// 一次登录。底下是抖音自己的登录页，这里只把要用的状态拿出来画原生界面。
@MainActor
public final class LoginSession: ObservableObject {
    private let page = DYLoginPage()
    private var forward: AnyCancellable?

    public init() {
        forward = page.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        page.showQR()
        #if DEBUG
        if ProcessInfo.processInfo.environment["AWE_SCAN"] == "1" { page.rehearse() }
        #endif
    }

    /// 扫码走到哪一步
    public enum Scan: Equatable { case waiting, scanned(device: String), confirmed }
    public var scan: Scan {
        switch page.scan {
        case .none: .waiting
        case .scanned(let d): .scanned(device: d)
        case .confirmed: .confirmed
        }
    }
    /// 扫码那个账号的头像
    public var face: URL? { page.face }
    /// 扫了又在手机上取消了
    public var isDeclined: Bool { page.declined }

    public var qr: UIImage? { page.qr }
    public var qrNote: String? { page.qrStatus }
    public var isRefreshingQR: Bool { page.refreshingQR }
    /// 码过期了，要换一张
    public var isQRExpired: Bool { page.qrStatus.map { $0.contains("失效") || $0.contains("过期") || $0.contains("刷新") } ?? false }
    public var message: String? { page.message }
    public var isBusy: Bool { page.busy }
    /// 还要等几秒才能重新获取验证码
    public var countdown: Int { page.countdown }
    public var isSignedIn: Bool { page.loggedIn }
    /// 已经登录上，正在保存登录信息，几秒就好
    public var isSaving: Bool { page.savingTrust }
    /// 抖音要求人机验证，得把网页露出来让用户自己完成
    public var needsWeb: Bool { page.needsWeb }
    public var webView: UIView { page.web }

    public func showQR(refresh: Bool = false) { page.showQR(refresh: refresh) }
    public func showPhone() { page.showCodeTab() }
    public func sendCode(to phone: String, area: Area) { page.sendCode(phone: phone.filter(\.isNumber), area: area.code) }
    public func signIn(phone: String, area: Area, code: String) { page.login(phone: phone.filter(\.isNumber), area: area.code, code: code.filter(\.isNumber)) }
    public func restart() { page.returnToLogin() }
}
