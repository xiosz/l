// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 首页、消息这些页面用浅色还是深色。看视频和直播一直是深色
enum Appearance: Int, CaseIterable {
    case system, light, dark
    static let key = "appearance"
    var title: String { ["自动", "浅色", "深色"][rawValue] }
    var scheme: ColorScheme? { [nil, .light, .dark][rawValue] }
}

/// 底色照抖音自己的配色表：浅色是白，深色是墨蓝，不用纯黑。看视频和直播不在此列，固定深色、底色取自画面
extension UIColor {
    static let page = pair(0xFFFFFF, 0x161823)
    static let grouped = pair(0xF8F8F8, 0x0E0F1A)
    static let card = pair(0xFFFFFF, 0x1D1F2A)
    static let ink = pair(0x161823, 0xFFFFFF)

    private static func pair(_ light: Int, _ dark: Int) -> UIColor {
        UIColor { t in
            let c = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(c >> 16) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// 普通页面的底
    static var page: Color { Color(uiColor: .page) }
    /// 设置这类分组页的底，和上面的卡片
    static var grouped: Color { Color(uiColor: .grouped) }
    static var card: Color { Color(uiColor: .card) }
    /// 实心的按钮和自己的气泡，上面的字用 page
    static var ink: Color { Color(uiColor: .ink) }
    /// 点赞、未读用的红。全局着色跟着文字走，不能用 accentColor
    static var brand: Color { Color("AccentColor") }
}

extension View {
    /// 列表自带的底要去掉，页面的底才透得出来
    func page(_ color: Color = .page) -> some View { scrollContentBackground(.hidden).background(color) }

    /// 看视频和直播：不管系统是浅色还是深色，都用深色
    func immersive() -> some View { environment(\.colorScheme, .dark).toolbarColorScheme(.dark, for: .navigationBar) }
}
