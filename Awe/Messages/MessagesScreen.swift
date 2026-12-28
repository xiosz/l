// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 消息：会话列表，互动消息和陌生人消息各占一行放在最上面
struct MessagesScreen: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router

    var body: some View {
        let inbox = Inbox.shared
        Group {
            if client.session == .guest {
                ContentUnavailableView { Label("未登录", systemImage: "bubble.left.and.bubble.right") } actions: {
                    Button("登录") { router.showsLogin = true }.buttonStyle(.glass)
                }
            } else {
                List {
                    entry("互动消息", "heart", router.unread) { router.open(.notices) }
                    if !inbox.strangers.isEmpty { entry("陌生人消息", "person.crop.circle.badge.questionmark", inbox.strangerUnread) { router.open(.strangers) } }
                    let pinned = inbox.conversations.filter(\.isPinned)
                    let rest = inbox.conversations.filter { !$0.isPinned }
                    // 置顶的连成一块，和下面的普通会话隔开
                    ForEach(Array(pinned.enumerated()), id: \.element.id) { i, c in
                        ConversationRow(conversation: c, pinnedEdge: (i == 0, i == pinned.count - 1))
                    }
                    if !pinned.isEmpty, !rest.isEmpty {
                        Color.clear.frame(height: 8).listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(.init())
                    }
                    ForEach(rest) { ConversationRow(conversation: $0) }
                    if inbox.conversations.isEmpty { state.frame(maxWidth: .infinity).padding(.vertical, 60).listRowSeparator(.hidden).listRowBackground(Color.clear) }
                }
                .listStyle(.plain)
                .refreshable { await reload(0) }
            }
        }
        .navigationTitle("消息")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(client.generation)|\(client.session)") {
            router.unread = await client.unreadNotices()
            // 停在这一页时隔一会儿看一次新消息，离开就停
            while !Task.isCancelled {
                await reload(8)
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func reload(_ interval: Double) async {
        async let a: Void = Inbox.shared.refresh(minInterval: interval)
        async let b: Void = Inbox.shared.refreshStrangers()
        _ = await (a, b)
    }

    @ViewBuilder private var state: some View {
        if let e = Inbox.shared.error {
            ContentUnavailableView { Label("无法加载", systemImage: "wifi.exclamationmark") } description: { Text(e) } actions: {
                Button("重试") { Task { await reload(0) } }.buttonStyle(.glass)
            }
        } else if Inbox.shared.hasLoaded { ContentUnavailableView("暂无私信", systemImage: "bubble") } else { ProgressView() }
    }

    private func entry(_ title: String, _ symbol: String, _ count: Int, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium)).frame(width: 52, height: 52).background(.primary.opacity(0.08), in: .circle)
                Text(title).font(.body)
                Spacer(minLength: 0)
                UnreadDot(count: count)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowInsets(.init(top: 11, leading: 20, bottom: 11, trailing: 20))
        .listRowBackground(Color.clear)
    }
}

/// 陌生人发来的，回复之后会进到普通会话里
struct StrangersScreen: View {
    var body: some View {
        List(Inbox.shared.strangers) { ConversationRow(conversation: $0) }
            .listStyle(.plain)
            .navigationTitle("陌生人消息")
            .navigationBarTitleDisplayMode(.inline)
            .overlay { if Inbox.shared.strangers.isEmpty { ContentUnavailableView("暂无消息", systemImage: "bubble") } }
            .refreshable { await Inbox.shared.refreshStrangers() }
    }
}

/// 名字后面的火花：图标和天数，没续上的是灰的
struct StreakBadge: View {
    let streak: Streak
    @State private var image: UIImage?
    var body: some View {
        HStack(spacing: 3) {
            Group {
                if let image = image ?? streak.icon.flatMap({ ImageStore.shared.cached($0, pixels: 121) }) { Image(uiImage: image).resizable().scaledToFit() }
                else { Color.clear }
            }
            .frame(width: 17, height: 19)
            Text(streak.text).font(.subheadline).monospacedDigit().lineLimit(1)
                .foregroundStyle(streak.color.map { Color(uiColor: UIColor(red: CGFloat($0 >> 16 & 255) / 255, green: CGFloat($0 >> 8 & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1)) } ?? .secondary)
        }
        .fixedSize()
        .task(id: streak.icon) { if let u = streak.icon { image = await ImageStore.shared.image(u, pixels: 121) } }
        .accessibilityElement(children: .ignore).accessibilityLabel("火花 \(streak.text)")
    }
}

private struct UnreadDot: View {
    let count: Int
    var isQuiet = false
    var body: some View {
        if count > 0 {
            if isQuiet { Circle().fill(.secondary).frame(width: 8, height: 8) } else {
                Text(count > 99 ? "99+" : "\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                    .background(Color.brand, in: .capsule)
            }
        }
    }
}

private struct ConversationRow: View {
    let conversation: Conversation
    /// 在置顶那一块里的位置：是不是第一行、最后一行。nil 是普通会话
    var pinnedEdge: (first: Bool, last: Bool)?
    @Environment(Router.self) private var router
    @State private var asksDelete = false

    var body: some View {
        let c = conversation
        Button { router.open(.chat(c)) } label: {
            HStack(spacing: 12) {
                Avatar(url: c.avatar, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(c.name).font(.body).lineLimit(1)
                        if let s = c.streak { StreakBadge(streak: s).layoutPriority(1) }
                        if c.isMuted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.tertiary) }
                        Spacer(minLength: 0)
                        if let d = c.date { Text(d.relative).font(.caption).foregroundStyle(.secondary) }
                    }
                    HStack(spacing: 6) {
                        RichText(c.preview, size: 17).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        UnreadDot(count: c.unread, isQuiet: c.isMuted)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .listRowInsets(.init(top: 11, leading: 20, bottom: 11, trailing: 20))
        .listRowBackground(pinnedBackground)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !c.isStranger {
                Button(c.isPinned ? "取消置顶" : "置顶", systemImage: c.isPinned ? "pin.slash" : "pin") { act { try await Inbox.shared.setPinned(c, !c.isPinned) } }.tint(.gray)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash") { asksDelete = true }.tint(.red)
            if !c.isStranger {
                Button(c.isMuted ? "取消免打扰" : "免打扰", systemImage: c.isMuted ? "bell" : "bell.slash") { act { try await Inbox.shared.setMuted(c, !c.isMuted) } }.tint(.gray)
            }
        }
        .confirmationDialog("删除会话？", isPresented: $asksDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { act { try await Inbox.shared.delete(c) } }
        }
    }

    @ViewBuilder private var pinnedBackground: some View {
        if let edge = pinnedEdge {
            let r: CGFloat = 20
            UnevenRoundedRectangle(topLeadingRadius: edge.first ? r : 0, bottomLeadingRadius: edge.last ? r : 0,
                                   bottomTrailingRadius: edge.last ? r : 0, topTrailingRadius: edge.first ? r : 0)
                .fill(.primary.opacity(0.06)).padding(.horizontal, 8)
        } else { Color.clear }
    }

    private func act(_ body: @escaping () async throws -> Void) {
        Task { do { try await body() } catch { router.handle(error) } }
    }
}
