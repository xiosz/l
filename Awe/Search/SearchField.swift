// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 和返回键同一行的搜索框。空着点「搜索」就搜灰字那个词
struct SearchField: View {
    @Binding var text: String
    let hint: String
    @FocusState.Binding var isFocused: Bool
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(hint, text: $text).focused($isFocused).submitLabel(.search).onSubmit(submit)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { text = ""; isFocused = true }
                    .labelStyle(.iconOnly).foregroundStyle(.tertiary).buttonStyle(.plain)
                    .frame(width: 28, height: 44).contentShape(.rect)
            }
            Divider().frame(height: 16)
            Button("搜索", action: submit).fontWeight(.medium).buttonStyle(.plain).frame(minHeight: 44).contentShape(.rect)
        }
        .font(.callout)
        .padding(.leading, 14).padding(.trailing, 16)
        .frame(height: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}
