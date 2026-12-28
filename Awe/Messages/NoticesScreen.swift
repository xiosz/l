// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 互动消息：评论、赞、@、新粉丝
struct NoticesScreen: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var group: Notice.Group = .all
    @State private var list = Paged<Notice> { try await AweClient.shared.notices(.all, $0) }

    var body: some View {
        Group {
            Group {
                if client.session == .guest {
                    ContentUnavailableView { Label("未登录", systemImage: "ellipsis.message") } actions: {
                        Button("登录") { router.showsLogin = true }.buttonStyle(.glass)
                    }
                } else { rows }
            }
            .navigationTitle("互动消息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if client.session == .signedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Picker("筛选", selection: $group) { ForEach(Notice.Group.allCases, id: \.self) { Text($0.title).tag($0) } }
                        } label: { Image(systemName: "line.3.horizontal.decrease") }
                            .accessibilityLabel("筛选")
                    }
                }
            }
        }
        .task(id: "\(client.generation)|\(client.session)") { router.unread = await client.unreadNotices() }
        .task(id: "\(group)|\(client.generation)|\(client.session == .signedIn)") {
            guard client.session == .signedIn else { return }
            let g = group
            list = Paged { try await AweClient.shared.notices(g, $0) }
            await list.loadMore()
        }
    }

    private var rows: some View {
        List(list.items) { n in
            NavigationLink(value: n.postID.map(Route.post) ?? n.author.map(Route.author)) {
                HStack(alignment: .top, spacing: 12) {
                    Avatar(url: n.avatar, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(n.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(n.action).font(.subheadline).foregroundStyle(.secondary)
                        if !n.detail.isEmpty { Text(n.detail).font(.subheadline).lineLimit(3) }
                        Text(n.date.relative).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let c = n.cover { RemoteImage(url: c, pixels: 200).frame(width: 46, height: 60).clipShape(.rect(cornerRadius: 8)) }
                }
            }
            .listRowBackground(Color.clear)
            .onAppear { if n.id == list.items.last?.id { Task { await list.loadMore() } } }
        }
        .listStyle(.plain)
        .refreshable { await list.reload() }
        .overlay {
            if list.items.isEmpty {
                if let e = list.error { ContentUnavailableView("无法加载", systemImage: "wifi.exclamationmark", description: Text(e.localizedDescription)) }
                else if list.hasLoaded, !list.isLoading { ContentUnavailableView("暂无消息", systemImage: "ellipsis.message") }
                else { ProgressView() }
            }
        }
    }
}
