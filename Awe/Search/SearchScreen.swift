// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 搜索：没输入时是历史记录、猜你想搜和热榜，输入时出联想词，提交后看作品和用户
struct SearchScreen: View {
    enum Scope: Hashable { case posts, users }
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var text = ""
    @State private var submitted: String?
    @State private var scope: Scope = .posts
    @State private var hints: [String] = []
    @State private var posts: Paged<Post>?
    @State private var users: Paged<Author>?
    @FocusState private var isTyping: Bool
    /// 返回键在右边那一竖条里（Duo 外屏、内屏横着），搜索框自己占顶上一行；否则和返回键同一行
    @State private var hasSideStrip = false

    var body: some View {
        Group {
            if submitted != nil { results } else if text.isEmpty { SearchHome(guesses: Bindable(router).guesses, search: submit, open: submit) } else { hintList }
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: hasSideStrip ? .title : nil)
        .toolbar {
            if !hasSideStrip {
                ToolbarItem(placement: .principal) { field.frame(minWidth: 200, idealWidth: 640, maxWidth: .infinity) }
            }
        }
        .safeAreaBar(edge: .top) { if hasSideStrip { field.padding(.horizontal, 16).padding(.bottom, 6) } }
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.trailing > 40 } action: { hasSideStrip = $0 }
        .onChange(of: text) { _, t in if t != submitted { submitted = nil } }
        .task(id: text) {
            guard !text.isEmpty, submitted == nil else { hints = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let r = await client.suggestions(text)
            if !Task.isCancelled { hints = r }
        }
    }

    private var field: some View {
        SearchField(text: $text, hint: router.guesses.first?.word ?? "搜索作品和用户", isFocused: $isTyping) {
            submit(text.isEmpty ? router.guesses.first?.word ?? "" : text)
        }
    }

    private var hintList: some View {
        List(hints, id: \.self) { h in
            Button { submit(h) } label: { Label(h, systemImage: "magnifyingglass").contentShape(.rect) }.buttonStyle(.plain).listRowBackground(Color.clear)
        }
        .listStyle(.plain)
    }

    @ViewBuilder private var results: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                TextTab(title: "作品", isOn: scope == .posts, font: .headline) { scope = .posts }
                TextTab(title: "用户", isOn: scope == .users, font: .headline) { scope = .users }
                Spacer()
                if scope == .posts, let posts, posts.items.contains(where: Listener.fits) {
                    Button { router.listen(posts.feed(from: 0, name: submitted ?? "")) } label: {
                        Label("听", systemImage: "headphones").font(.subheadline.weight(.medium)).labelIconToTitleSpacing(5).frame(height: 40).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel("听这些结果").transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            if scope == .posts, let posts {
                ScrollView { PostGrid(list: posts, style: .cards, emptyText: "没有找到相关作品", name: submitted ?? "") }
                    .task(id: ObjectIdentifier(posts)) { if !posts.hasLoaded { await posts.loadMore() } }
            } else if let users {
                List(users.items) { a in
                    NavigationLink(value: Route.author(a)) {
                        HStack(spacing: 12) { Avatar(url: a.avatar, size: 44); Text(a.name) }
                    }
                    .listRowBackground(Color.clear)
                    .onAppear { if a.id == users.items.last?.id { Task { await users.loadMore() } } }
                }
                .listStyle(.plain)
                .overlay {
                    if users.items.isEmpty {
                        if let e = users.error { ContentUnavailableView("无法搜索", systemImage: "magnifyingglass", description: Text(e.localizedDescription)) }
                        else if users.hasLoaded, !users.isLoading { ContentUnavailableView("没有找到相关用户", systemImage: "person") }
                        else { ProgressView() }
                    }
                }
                .task(id: ObjectIdentifier(users)) { if !users.hasLoaded { await users.loadMore() } }
            }
        }
    }

    private func submit(_ t: String) {
        let q = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        // 抖音的搜索接口不给游客用
        guard client.session == .signedIn else { router.say("请先登录"); router.showsLogin = true; return }
        show(q, Paged { try await AweClient.shared.searchPosts(q, $0) })
    }

    /// 点热榜就是搜这个词。没登录搜不了，先放这条热点自己的视频
    private func submit(_ topic: HotTopic) {
        guard client.session != .signedIn else { submit(topic.title); return }
        show(topic.title, Paged { try await AweClient.shared.posts(on: topic, $0) })
    }

    private func show(_ q: String, _ found: Paged<Post>) {
        posts = found
        users = Paged { try await AweClient.shared.searchUsers(q, $0) }
        scope = .posts
        SearchHistory.shared.add(q)
        text = q
        submitted = q
        isTyping = false
    }
}
