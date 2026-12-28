// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 写成大字的切换：当前的是正文颜色，其余压淡
struct TextTab: View {
    let title: String
    let isOn: Bool
    var font: Font = .title2.bold()
    /// 字后面的小图标
    var mark: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title).font(font)
                if let mark { Image(systemName: mark).font(.caption.weight(.heavy)) }
            }
            .foregroundStyle(isOn ? .primary : .tertiary)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
