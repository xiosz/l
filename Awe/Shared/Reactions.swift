// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 一条作品在界面上的互动状态。点下去马上变，接口没成功再退回去。
@MainActor
@Observable
final class Reaction {
    var isLiked: Bool
    var likes: Int
    /// 戳了几下，图标跟着跳
    private(set) var pokes = 0
    @ObservationIgnored private var lastPoke = Date.distantPast
    var isCollected: Bool
    var collects: Int
    var comments: Int
    var isFollowed: Bool

    init(_ p: Post, client: AweClient) {
        let generation = client.generation
        let current = p.sessionGeneration == generation
        isLiked = current && p.isLiked
        likes = p.likes
        isCollected = current && p.isCollected
        collects = p.collects
        comments = p.comments
        isFollowed = current && p.author.isFollowed
        // 换号时正在播放的作品会保留。只补当前账号的标记，避免覆盖用户刚点的操作。
        if !current, p.live == nil, client.session == .signedIn {
            Task { [weak self] in
                guard client.generation == generation, let fresh = try? await client.post(p.id),
                      client.generation == generation, let self else { return }
                if !liking.hasIntent { isLiked = fresh.isLiked; likes = fresh.likes }
                if !collecting.hasIntent { isCollected = fresh.isCollected; collects = fresh.collects }
                if !following.hasIntent { isFollowed = fresh.author.isFollowed }
            }
        }
    }

    /// 点赞键。连着快戳一直是赞，不会赞了又取消；停一下再点才是取消。返回这一下要不要冒爱心
    @discardableResult
    func pokeLike(_ post: Post, client: AweClient, router: Router) -> Bool {
        guard client.session == .signedIn else { router.showsLogin = true; return false }
        let isFast = Date.now.timeIntervalSince(lastPoke) < 0.7
        lastPoke = .now
        if isLiked, !isFast { setLike(false, post, client: client, router: router); return false }
        setLike(true, post, client: client, router: router)
        pokes += 1
        Hearts.buzz()
        return true
    }

    func setLike(_ on: Bool, _ post: Post, client: AweClient, router: Router) {
        guard on != isLiked else { return }
        guard client.session == .signedIn else { router.showsLogin = true; return }
        isLiked = on
        likes += on ? 1 : -1
        liking.want(on, from: !on) { try await client.setLiked(post, $0) } failed: { [self] back, error in
            if isLiked != back { isLiked = back; likes += back ? 1 : -1 }
            router.handle(error)
        }
    }

    func toggleCollect(_ post: Post, client: AweClient, router: Router) {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        let on = !isCollected
        isCollected = on
        collects += on ? 1 : -1
        collecting.want(on, from: !on) { try await client.setCollected(post, $0) } failed: { [self] back, error in
            if isCollected != back { isCollected = back; collects += back ? 1 : -1 }
            router.handle(error)
        }
    }

    func toggleFollow(_ post: Post, client: AweClient, router: Router) {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        let on = !isFollowed
        isFollowed = on
        following.want(on, from: !on) { try await client.setFollowed(post.author, $0) } failed: { [self] back, error in
            isFollowed = back
            router.handle(error)
        }
    }

    @ObservationIgnored private let liking = LastWins()
    @ObservationIgnored private let collecting = LastWins()
    @ObservationIgnored private let following = LastWins()
}

/// 界面点了马上变，发给抖音的只有停手以后的结果，来回点又点回原样就不发。
/// 几秒里连着发十几次赞和取消赞，会被当成机器，登录都可能作废
@MainActor
private final class LastWins {
    private let generation = AweClient.shared.generation
    private var confirmed: Bool?
    var hasIntent: Bool { confirmed != nil }
    private var wanted = false
    private var changed = Date.distantPast
    private var isRunning = false

    func want(_ on: Bool, from old: Bool, send: @escaping (Bool) async throws -> Void, failed: @escaping (Bool, Error) -> Void) {
        if confirmed == nil { confirmed = old }
        wanted = on
        changed = .now
        guard !isRunning else { return }
        isRunning = true
        Task {
            defer { isRunning = false }
            while true {
                while Date.now.timeIntervalSince(changed) < 0.6 { try? await Task.sleep(for: .milliseconds(150)) }
                let on = wanted
                guard generation == AweClient.shared.generation, on != confirmed else { return }
                do { try await send(on); confirmed = on } catch {
                    guard generation == AweClient.shared.generation else { return }
                    // 发的时候又点了，以最后点的为准；没再点就退回去
                    if wanted == on { failed(!on, error); return }
                    confirmed = !on
                }
            }
        }
    }
}

@MainActor
enum Reactions {
    private static var all: [String: Reaction] = [:]
    private static var generation = 0
    private static var session = AweClient.Session.unknown

    static func of(_ post: Post) -> Reaction {
        let client = AweClient.shared
        if generation != client.generation || session != client.session {
            all.removeAll()
            generation = client.generation
            session = client.session
        }
        if let r = all[post.id] { return r }
        let r = Reaction(post, client: client)
        all[post.id] = r
        return r
    }
}

extension Int {
    /// 12345 → 1.2万
    var short: String {
        switch self {
        case ..<0: "0"
        case ..<10_000: String(self)
        case ..<100_000_000: Self.trim(Double(self) / 10_000) + "万"
        default: Self.trim(Double(self) / 100_000_000) + "亿"
        }
    }
    private static func trim(_ v: Double) -> String {
        let s = String(format: v < 100 ? "%.1f" : "%.0f", (v * 10).rounded(.down) / 10)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
}

extension Double {
    var clock: String {
        let t = Int(self.isFinite ? Swift.max(self, 0) : 0)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}
