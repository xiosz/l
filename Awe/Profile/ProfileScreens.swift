// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 我
struct MeScreen: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var kind: Library = .posts
    @State private var lists: [Library: Paged<Post>] = [:]
    @State private var resume = GridResume()

    var body: some View {
        Group {
            switch client.session {
            case .signedIn: content
            case .guest:
                ContentUnavailableView {
                    Label("未登录", systemImage: "person.crop.circle")
                } actions: {
                    Button("登录") { router.showsLogin = true }.buttonStyle(.glass)
                    Button("设置") { router.open(.settings) }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.top, 10)
                }
            case .unknown: ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("消息", systemImage: "bubble") { router.open(.messages) }.badge(router.allUnread)
            }
        }
        .onChange(of: client.generation) { lists = [:] }
    }

    private var content: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let me = client.me { ProfileHeader(profile: me) { settings } } else { ProgressView().padding(60) }
                Picker("分类", selection: $kind) { ForEach(Library.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                PostGrid(list: list(kind), name: kind.title, resume: resume).id(kind)
            }
        }
        .watchedJump(resume)
        .refreshable {
            await client.loadMe()
            await list(kind).reload()
        }
        .task(id: kind) { if !list(kind).hasLoaded { await list(kind).loadMore() } }
        // 启动时没拿到资料的话，进来再拿一次，不然一直转圈
        .task { if client.me == nil { await client.loadMe() } }
    }

    /// 放在页面里：Duo 外屏右边那一栏放不下几个按钮
    private var settings: some View {
        Button("设置", systemImage: "gearshape") { router.open(.settings) }
            .labelStyle(.iconOnly).fontWeight(.semibold).buttonStyle(.bordered).buttonBorderShape(.circle).foregroundStyle(.primary)
    }

    private func list(_ k: Library) -> Paged<Post> {
        if let l = lists[k] { return l }
        let l = Paged<Post> { try await AweClient.shared.library(k, $0) }
        DispatchQueue.main.async { if lists[k] == nil { lists[k] = l } }
        return l
    }
}

/// 别人的主页
struct AuthorScreen: View {
    let author: Author
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var profile: Profile?
    @State private var followed: Bool?
    @State private var followHaptic = 0
    @State private var live: LiveRoom?
    @State private var list: Paged<Post>
    @State private var resume = GridResume()
    @Namespace private var zoom

    init(author: Author) {
        self.author = author
        _list = State(initialValue: Paged { try await AweClient.shared.posts(of: author, $0) })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ProfileHeader(profile: profile, fallback: author) {
                    if !client.isMe(author) {
                        Button("私信", systemImage: "bubble") { message() }
                            .labelStyle(.iconOnly).fontWeight(.semibold).buttonStyle(.bordered).buttonBorderShape(.circle).foregroundStyle(.primary)
                        if let followed {
                            Button(followed ? "已关注" : "关注") { setFollowed(!followed) }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .foregroundStyle(followed ? .secondary : .primary)
                                .sensoryFeedback(.success, trigger: followHaptic)
                        } else {
                            ProgressView().controlSize(.small).frame(width: 60, height: 32)
                        }
                    }
                }
                Text("作品 \(profile?.works.short ?? "")").font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 22).padding(.bottom, 10)
                PostGrid(list: list, name: author.name, resume: resume)
            }
        }
        .contentMargins(.bottom, live == nil ? 0 : 76, for: .scrollContent)
        .watchedJump(resume, bottom: live == nil ? 12 : 76)
        .overlay(alignment: .bottom) {
            if let live {
                LiveDock(room: live) { openLive(live) }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .matchedTransitionSource(id: "profile-live", in: zoom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: live?.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("刷新", systemImage: "arrow.clockwise") { Task { await refresh() } }
            }
        }
        // 关注状态单独加载，等它确定了再显示按钮，作品和资料可以同时拉取。
        .task(id: client.generation) {
            followed = nil
            await loadFollow()
        }
        .task {
            async let works: Void = list.loadMore()
            async let liveTask: LiveRoom? = client.liveRoom(of: author)
            do { profile = try await client.profile(author) } catch { router.handle(error) }
            live = await liveTask
            await works
        }
    }

    private func refresh() async {
        async let follow: Void = loadFollow()
        async let works: Void = list.reload()
        async let liveTask: LiveRoom? = client.liveRoom(of: author)
        if let p = try? await client.profile(author) { profile = p }
        live = await liveTask
        _ = await (works, follow)
    }

    private func loadFollow() async {
        let generation = client.generation
        let value = client.session == .signedIn ? await client.isFollowing(author) : author.isFollowed
        guard !Task.isCancelled, generation == client.generation else { return }
        followed = value
    }

    private func message() {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        router.open(.chat(Inbox.shared.conversation(with: profile?.author ?? author)))
    }

    private func setFollowed(_ on: Bool) {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        let generation = client.generation
        withAnimation(.snappy) { followed = on }
        if on { followHaptic += 1 }
        Task {
            do { try await client.setFollowed(author, on) } catch {
                guard generation == client.generation, followed == on else { return }
                withAnimation { followed = !on }
                router.handle(error)
            }
        }
    }

    private func openLive(_ room: LiveRoom) {
        LiveLineup.rooms = [room]
        router.open(.live(room, "profile-live", zoom))
    }
}

/// 头像、名字、三个数字、简介，没有封面和底色
struct ProfileHeader<Action: View>: View {
    var profile: Profile?
    var fallback: Author?
    @ViewBuilder var action: Action

    var body: some View {
        let author = profile?.author ?? fallback
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Avatar(url: author?.avatar, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(author?.name ?? " ").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    if let place = profile?.place, !place.isEmpty { Text(place).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                action
            }
            HStack(spacing: 20) {
                stat(profile?.followers, "粉丝")
                stat(profile?.likes, "获赞")
                stat(profile?.following, "关注")
            }
            if let s = profile?.signature, !s.isEmpty { RichText(s, size: 18).font(.subheadline).lineLimit(6).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 8)
        .animation(.smooth(duration: 0.25), value: profile?.followers)
    }

    private func stat(_ n: Int?, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(n?.short ?? "–").font(.headline.monospacedDigit()).contentTransition(.numericText())
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
