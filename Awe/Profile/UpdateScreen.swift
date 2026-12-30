// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 设置里的「检测更新」
struct UpdateRow: View {
    @Environment(Router.self) private var router
    @State private var isChecking = false
    private let updater = Updater.shared

    var body: some View {
        Button {
            guard !isChecking else { return }
            isChecking = true
            Task {
                defer { isChecking = false }
                do { if let r = try await updater.check() { router.open(.update(r)) } else { router.say("已是最新版本") } } catch { router.say(error.localizedDescription) }
            }
        } label: {
            HStack(spacing: 6) {
                Text("检测更新")
                Spacer()
                if isChecking { ProgressView() } else if let v = updater.latest {
                    Text(v).foregroundStyle(.secondary)
                    if updater.hasNews { NewsDot() }
                }
            }
            .contentShape(.rect)
        }
    }
}

/// 新版本和更新日志
struct UpdateScreen: View {
    let release: Updater.Release
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(release.version).font(.largeTitle.bold()).monospacedDigit()
                if let date = release.date { Text(date.formatted(date: .long, time: .omitted)).font(.subheadline).foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 8) { ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) } }.padding(.top, 14)
            }
            .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 10) {
                if let url = Updater.lcsign(release) {
                    Button { openURL(url) } label: { label("用 LCSign 安装").foregroundStyle(.page) }.buttonStyle(.glassProminent)
                    Button { openURL(release.page) } label: { label("去更新") }.buttonStyle(.glass)
                } else {
                    Button { openURL(release.page) } label: { label("去更新").foregroundStyle(.page) }.buttonStyle(.glassProminent)
                }
            }
            .buttonBorderShape(.capsule).frame(maxWidth: 420).padding(.horizontal, 20).padding(.bottom, 8)
        }
        .navigationTitle("新版本")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { Updater.shared.markSeen() }
    }

    /// 实心按钮的底色是前景色，深色模式下是白的，字要反过来
    private func label(_ t: String) -> some View { Text(t).fontWeight(.semibold).frame(maxWidth: .infinity).frame(height: 34) }

    private var lines: [String] { release.notes.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }

    /// 日志里用得到的就这几样：标题、列表、粗体和链接
    @ViewBuilder private func line(_ s: String) -> some View {
        if s.hasPrefix("#") {
            text(s.drop { $0 == "#" || $0 == " " }).font(.headline).padding(.top, 8)
        } else if let mark = ["- ", "* ", "• "].first(where: s.hasPrefix) {
            HStack(alignment: .firstTextBaseline, spacing: 8) { Text("·").foregroundStyle(.secondary); text(s.dropFirst(mark.count)) }
        } else { text(s[...]) }
    }

    private func text(_ s: Substring) -> Text { Text((try? AttributedString(markdown: String(s), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(String(s))) }
}
