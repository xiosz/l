// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 直播：和首页一样的卡片，关注的人排在前面
struct LiveGrid: View {
    var isFront = true
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var rooms: [LiveRoom] = []
    @State private var error: String?
    @State private var isLoading = false
    @Namespace private var zoom

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 260), spacing: Shelf.gap)], spacing: Shelf.gap) {
                ForEach(rooms) { r in
                    Button { LiveLineup.rooms = rooms; router.open(.live(r, r.id, zoom)) } label: { card(r) }
                        .buttonStyle(.plain)
                        .onAppear { if r.id == rooms.last?.id { Task { await load(reset: false) } } }
                }
            }
            .padding(.horizontal, Shelf.gap)
        }
        .refreshable { await load(reset: true) }
        .overlay {
            if rooms.isEmpty {
                if let error {
                    ContentUnavailableView { Label("无法加载直播", systemImage: "wifi.exclamationmark") } description: { Text(error) } actions: {
                        Button("重试") { Task { await load(reset: true) } }.buttonStyle(.glass)
                    }
                } else { ProgressView().controlSize(.large) }
            }
        }
        .task(id: isFront) { if isFront, rooms.isEmpty { await load(reset: true) } }
    }

    private func card(_ r: LiveRoom) -> some View {
        VStack(spacing: 0) {
            RemoteImage(url: r.cover, pixels: 640).aspectRatio(3 / 4, contentMode: .fit)
                .matchedTransitionSource(id: r.id, in: zoom) { $0.clipShape(.rect(cornerRadius: CardFoot.radius)) }
            CardFoot(title: r.title.isEmpty ? " " : r.title, author: r.owner, symbol: "eye", count: r.viewers, lines: 1)
        }
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(r.owner.name)，\(r.title)，\(r.viewers)人在看")
    }

    private func load(reset: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let more = try await client.liveRooms(reset: reset)
            let mine = reset ? await client.followedLiveRooms() : []
            var seen = Set<String>(), out: [LiveRoom] = []
            for r in mine + (reset ? [] : rooms) + more where seen.insert(r.id).inserted { out.append(r) }
            #if DEBUG
            // 调试横屏直播的布局用
            if ProcessInfo.processInfo.environment["AWE_LANDSCAPE"] == "1" { out.sort { !$0.isPortrait && $1.isPortrait } }
            #endif
            rooms = out
            error = nil
        } catch { if rooms.isEmpty { self.error = error.localizedDescription } }
    }
}
