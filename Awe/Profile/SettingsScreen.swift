// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

struct SettingsScreen: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var wifi = QualityPreference[cellular: false]
    @State private var cellular = QualityPreference[cellular: true]
    @State private var source = FeedSource.current
    @State private var cache: Int?
    @AppStorage(Appearance.key) private var appearance = 0
    @AppStorage("play.autonext") private var autoNext = false

    var body: some View {
        Form {
            Group {
                Section {
                    Picker("外观", selection: $appearance) { ForEach(Appearance.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                    NavigationLink("频道") { StreamSettings().page(.grouped) }
                    Toggle("自动连播", isOn: $autoNext).tint(.green)
                    Toggle("隐藏消息未读角标", isOn: Bindable(router).hidesBadge).tint(.green)
                }
                Section {
                    Picker("推荐来源", selection: $source) {
                        Text("App").tag(FeedSource.app)
                        Text("Web").tag(FeedSource.web)
                    }
                    .onChange(of: source) { _, s in
                        FeedSource.current = s
                        Resume.clear()
                        // 正在看的这条照常放，后面的换掉
                        Task { await router.recommended.renew() }
                    }
                } footer: {
                    Text("App 以竖屏短视频为主，不按账号推荐。\nWeb 登录后按账号推荐，横屏长视频较多。")
                }
                Section("清晰度") {
                    picker("Wi-Fi", $wifi) { QualityPreference[cellular: false] = $0 }
                    picker("蜂窝网络", $cellular) { QualityPreference[cellular: true] = $0 }
                }
                danmaku
                Section("存储") {
                    LabeledContent("缓存", value: cache.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "–")
                    Button("清除缓存") {
                        Task {
                            await Task.detached { AweClient.clearCache() }.value
                            await measure()
                        }
                    }
                    .disabled((cache ?? 0) == 0)
                }
                Section {
                    Link(destination: URL(string: "https://github.com/huami1314/Awe/issues")!) {
                        HStack { Text("反馈"); Spacer(); Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                    .foregroundStyle(.primary).accessibilityHint("在 GitHub 上打开")
                    ShareFileButton(title: "导出诊断日志") { try await Diagnostics.export() }
                }
                Section {
                    VersionRow()
                    UpdateRow()
                    NavigationLink("开源许可") { LicensesScreen().page() }
                }
                if client.session == .signedIn {
                    Section {
                        SignOutButton()
                    }
                }
            }
            .listRowBackground(Color.card)
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
    }

    @ViewBuilder private var danmaku: some View {
        @Bindable var s = DanmakuSettings.shared
        Section {
            Toggle("弹幕", isOn: $s.isOn.animation(.smooth)).tint(.green)
            if s.isOn { DanmakuOptions() }
        }
    }

    private func picker(_ title: String, _ value: Binding<Quality>, _ save: @escaping (Quality) -> Void) -> some View {
        Picker(title, selection: value) { ForEach(QualityPreference.choices, id: \.self) { Text($0.title).tag($0) } }
            .onChange(of: value.wrappedValue) { _, q in save(q) }
    }

    private func measure() async { cache = await Task.detached { AweClient.cacheBytes() }.value }
}

struct LicensesScreen: View {
    private let texts = ["NOTICE", "LICENSE"].map { Bundle.main.url(forResource: $0, withExtension: nil).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) { ForEach(texts, id: \.self) { Text($0) } }
                .font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 频道的顺序和开关
private struct StreamSettings: View {
    @Environment(Router.self) private var router
    var body: some View {
        @Bindable var order = StreamOrder.shared
        List {
            Section {
                ForEach($order.all, id: \.self, editActions: .move) { $s in
                    let isOn = order.shown.contains(s)
                    HStack(spacing: 14) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Toggle(s == .nearby ? "同城" : s.title, isOn: Binding(get: { isOn }, set: { order.show(s, $0) })).tint(.green)
                    }
                        // 至少留一个
                        .disabled(isOn && order.shown.count == 1)
                }
            }
                .listRowBackground(Color.card)
        }
        .navigationTitle("频道")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: order.shown) { _, shown in if !shown.contains(router.stream) { router.stream = order.first } }
    }
}
