// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import AweCore
import SwiftUI

/// 听抖音：把一条视频流当歌单放。和看视频共用同一份列表、同一个播放器，进出都不断声。
/// 直播和图文听不了，跳过去
@MainActor
@Observable
final class Listener: Hashable {
    nonisolated static func == (a: Listener, b: Listener) -> Bool { a === b }
    nonisolated func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }

    enum Source: Hashable {
        case stream(Stream)
        /// 搜索结果、某个人的作品，带着它的名字
        case list(FeedModel, String)
        @MainActor var name: String { switch self { case .stream(let s): s.title; case .list(_, let n): n } }
    }

    /// 多久以后停
    enum Sleep: Hashable { case at(Date), afterThis }

    private(set) var source: Source
    /// 能换着听的：从哪儿点进来的，和首页那几条流
    let sources: [Source]
    var repeatsOne = false
    var sleep: Sleep?
    /// 离停下还有几分钟
    private(set) var minutesLeft: Int?
    private(set) var isFront = false
    @ObservationIgnored private let router: Router
    @ObservationIgnored private let center = NowPlaying()
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var events: [NSObjectProtocol] = []
    /// 被电话打断前正放着
    @ObservationIgnored private var wasPlaying = false

    var model: FeedModel { switch source { case .stream(let s): router.model(s); case .list(let m, _): m } }
    var pool: PlayerPool { model.pool }
    var current: Post? { model.current.flatMap { Self.fits($0) ? $0 : nil } }
    var queue: [Post] { model.posts.filter(Self.fits) }
    var hasNext: Bool { model.hasMore || next(1) != nil }

    static func fits(_ p: Post) -> Bool { p.live == nil && !p.isGallery }

    init(_ source: Source, router: Router) {
        self.source = source
        self.router = router
        let streams = StreamOrder.shared.shown.filter { $0 != .live }.reversed().map(Source.stream)
        if case .list = source { sources = [source] + streams } else { sources = Array(streams) }
    }

    // MARK: 进出

    func setFront(_ on: Bool) {
        guard on != isFront else { return }
        isFront = on
        on ? begin() : end()
    }

    /// 整页退出来了。没有哪个视频页在用的播放器就此放掉
    func close() {
        setFront(false)
        if !model.isShown { pool.stop() }
    }

    func pick(_ new: Source) {
        guard new != source else { return }
        let rate = pool.rate
        end()
        if !model.isShown { pool.stop() }
        source = new
        // 退回去看的也是这一条流
        if case .stream(let s) = new { router.stream = s }
        pool.rate = rate
        begin()
    }

    private func begin() {
        let model = model, pool = pool
        if !model.isShown { pool.setSuspended(false) }
        pool.listens = true
        pool.onFinish = { [weak self] in self?.finished() ?? false }
        center.bind(self)
        Task {
            await model.loadIfNeeded()
            guard isFront, model === self.model else { return }
            if current == nil { await step(1) } else { play(model.index) }
        }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.check()
            }
        }
        let bell = NotificationCenter.default
        events = [
            bell.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                let info = n.userInfo, began = info?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                let resumes = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0).contains(.shouldResume)
                MainActor.assumeIsolated { self?.interrupted(began, resumes: resumes) }
            },
            // 拔了耳机就停，不能突然外放
            bell.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
                guard n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated { self?.setPlaying(false) }
            },
        ]
    }

    private func end() {
        watch?.cancel()
        events.forEach(NotificationCenter.default.removeObserver)
        events = []
        center.unbind()
        pool.onFinish = nil
        // 盖着它的视频页自己会接着管；没有的话就停
        if !model.isShown { pool.setSuspended(true) }
        pool.listens = false
    }

    // MARK: 换条

    /// 前面或后面第一条能听的
    private func next(_ by: Int) -> Int? {
        var i = model.index + by
        while model.posts.indices.contains(i) { if Self.fits(model.posts[i]) { return i }; i += by }
        return nil
    }

    func step(_ by: Int) async {
        // 刚开始放的那几秒里，按上一条是换条；放了一会儿再按是从头听
        if by < 0, pool.clock.time > 5 || next(-1) == nil { seek(0); return }
        for _ in 0..<4 where by > 0 && next(by) == nil && model.hasMore { await model.loadMore() }
        guard let i = next(by) else { return }
        play(i)
    }

    func play(_ post: Post) {
        guard let i = model.posts.firstIndex(of: post) else { return }
        if i == model.index { setPlaying(true) } else { play(i) }
    }

    private func play(_ i: Int) {
        if model.index != i || pool.currentID != model.posts[i].id { model.moved(to: i) }
        model.settled(near: [next(1), next(-1)].compactMap { $0 })
        center.update(self)
    }

    /// 放完一条。返回 true 是已经安排好了，否则从头再放
    private func finished() -> Bool {
        if sleep == .afterThis {
            sleep = nil
            setPlaying(false)
            seek(0)
            return true
        }
        if repeatsOne { return false }
        guard hasNext else { setPlaying(false); seek(0); return true }
        Task { await step(1) }
        return true
    }

    // MARK: 播放

    func setPlaying(_ on: Bool) {
        guard pool.clock.isPaused == on else { return }
        on ? pool.resume() : pool.pause()
        center.update(self)
    }

    func toggle() { setPlaying(pool.clock.isPaused) }

    func seek(_ to: Double) {
        let end = pool.clock.duration
        pool.scrub(to: min(max(to, 0), end > 1 ? end - 1 : max(to, 0)), final: true)
        center.update(self)
    }

    func skip(_ by: Double) { seek(pool.clock.time + by) }

    private func interrupted(_ began: Bool, resumes: Bool) {
        if began { wasPlaying = !pool.clock.isPaused; setPlaying(false) } else if resumes, wasPlaying { setPlaying(true) }
    }

    /// 半秒看一次：到点了没有，锁屏上的字要不要换。回了桌面界面不刷新，所以不靠界面来触发
    private func check() {
        if case .at(let date) = sleep {
            let left = date.timeIntervalSinceNow
            if left <= 0 { sleep = nil; setPlaying(false) }
            let m = left > 0 ? Int((left / 60).rounded(.up)) : nil
            if m != minutesLeft { minutesLeft = m }
        } else if minutesLeft != nil { minutesLeft = nil }
        center.refresh(self)
    }
}
