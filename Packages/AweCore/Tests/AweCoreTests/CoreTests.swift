// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import AweCore

/// 真连抖音的只读检查（不登录、不发任何写请求）
@MainActor
struct LiveReadTests {
    @Test func guestFeed() async throws {
        let b = DouyinBridge()
        let t = Date()
        let page = try await b.fetchFeed()
        print("FEED n=\(page.items.count) more=\(page.hasMore) ms=\(Int(Date().timeIntervalSince(t) * 1000)) web=\(b.webIfLoaded != nil)")
        for a in page.items.prefix(6) {
            print("· \(a.id) \(Int(a.width))x\(Int(a.height)) dur=\(a.duration) gears=\(a.gears?.map(\.res) ?? []) img=\(a.images.count) play=\(a.play?.prefix(60) ?? "-") live=\(a.live != nil) ad=\(a.isAd ?? false)")
        }
        #expect(!page.items.isEmpty)
        if let a = page.items.first(where: { $0.stats.comment > 0 }) {
            let c = try await b.fetchComments(a.id, cursor: 0)
            print("COMMENTS n=\(c.items.count) total=\(c.total) web=\(b.webIfLoaded != nil)")
        }
    }
}
