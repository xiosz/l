// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 看视频时角上那颗按钮里的工具：搜索，和这条作品的播放设置
struct WatchTools: View {
    let model: FeedModel
    /// 四条主要的流：没有返回键，回首页和「我」放在这里
    let isMain: Bool
    let press: ToolPress
    let namesOnRight: Bool
    let room: CGFloat
    let opensUp: Bool
    @Binding var isOpen: Bool
    let onShow: (Bool) -> Void
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router

    var body: some View { ToolStrip(items: items, press: press, namesOnRight: namesOnRight, room: room, opensUp: opensUp, isOpen: $isOpen, onShow: onShow) }

    private var items: [ToolItem] {
        let search = ToolItem(title: "搜索", symbol: "magnifyingglass", action: .run { router.open(.search) })
        let home = ToolItem(title: "首页", symbol: "square.grid.2x2", action: .run(router.back))
        let settings = ToolItem(title: "设置", symbol: "gearshape", action: .run { router.open(.settings) })
        let me = ToolItem(title: "我", symbol: "person", action: .run { router.open(.me) })
        // 数据流没有下拉刷新，换一批放这里
        let refresh = ToolItem(title: "刷新", symbol: "arrow.clockwise", action: .run { Task { await model.reload() } })
        let head = isMain ? [refresh, home, me, search] : [search]
        guard let post = model.current, post.live == nil else { return head + [settings] }

        let tools = PostTools(post: post, model: model, client: client, router: router)
        if post.isGallery {
            return head + [
                    ToolItem(title: "保存", symbol: "square.and.arrow.down", action: .run(tools.save)),
                    ToolItem(title: "不感兴趣", symbol: "hand.thumbsdown", action: .run(tools.dislike)), settings]
        }
        let pool = model.pool, quality = pool.clock.pendingQuality ?? pool.clock.quality
        var items = head
        items.append(ToolItem(title: "听抖音", symbol: "headphones", action: .run { isMain ? router.listen(router.stream) : router.listen(model) }))
        items.append(ToolItem(title: "倍速", symbol: "gauge.with.dots.needle.67percent", text: pool.rate == 1 ? nil : pool.rate.speed, action: .menu {
            tools.rates.map { r in UIAction(title: r == 1 ? "正常" : r.speed, state: r == pool.rate ? .on : .off) { _ in pool.rate = r } }
        }))
        if !post.qualities.isEmpty {
            items.append(ToolItem(title: "清晰度", symbol: "sparkles.tv", action: .menu {
                ([.auto] + post.qualities).map { q in UIAction(title: q.title, state: q == quality ? .on : .off) { _ in pool.setQuality(q) } }
            }))
        }
        items.append(ToolItem(title: "更多", symbol: "ellipsis", hasNews: Updater.shared.hasNews, action: .menu {
            [UIAction(title: "保存到相册", image: UIImage(systemName: "square.and.arrow.down")) { _ in tools.save() },
             UIAction(title: "不感兴趣", image: UIImage(systemName: "hand.thumbsdown")) { _ in tools.dislike() },
             UIMenu(options: .displayInline, children: [UIAction(title: "设置", image: UIImage(systemName: "gearshape")) { _ in router.open(.settings) }])]
        }))
        return items
    }
}

/// 对一条作品能做的事，工具条和面板里的「更多」共用
@MainActor
struct PostTools {
    let post: Post
    let model: FeedModel
    let client: AweClient
    let router: Router

    /// 长按锁定的速度不一定在这几档里，也要列出来
    var rates: [Float] { Set([0.5, 0.75, 1, 1.25, 1.5, 2, 3, model.pool.rate]).sorted() }

    func save() {
        router.say("正在保存")
        Task {
            do { try await PhotoSaver.save(post); router.say("已保存到相册") } catch { router.handle(error) }
        }
    }

    func dislike() {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        model.remove(post)
        Task { do { try await client.notInterested(post); router.say("将减少推荐此类内容") } catch { router.handle(error) } }
    }
}
