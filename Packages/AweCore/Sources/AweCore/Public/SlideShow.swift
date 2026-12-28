// SPDX-License-Identifier: GPL-3.0-only
import UIKit

/// 显示图集的一方
@MainActor
public protocol GallerySurface: AnyObject {
    /// 现在停在第几张
    var page: Int { get }
    /// 这一张已经能看了。没加载出来时不计时
    var isPageReady: Bool { get }
    /// 这一张至少停几秒。实况照片等它放完一遍
    var dwell: Double { get }
    func turn(to page: Int, animated: Bool)
    /// 是不是当前条、有没有在放。实况照片跟着它动
    func play(_ on: Bool)
}

/// 图集自己往后翻。手动翻过就停在那里，点一下暂停再继续才接着自动翻。
@MainActor
final class SlideShow {
    private let clock: PlaybackClock
    private var task: Task<Void, Never>?
    private(set) var isRunning = false
    private(set) weak var surface: GallerySurface?
    private static let tick = 0.25

    init(clock: PlaybackClock) { self.clock = clock }

    func enter(_ count: Int, on s: GallerySurface?) {
        surface = s
        clock.pageCount = count
        clock.page = min(s?.page ?? 0, max(count - 1, 0))
        clock.pageProgress = 0
        clock.isHeld = count < 2 || UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning
    }

    func leave() {
        run(false)
        surface = nil
        clock.pageCount = 0
    }

    func attach(_ s: GallerySurface) {
        surface = s
        s.turn(to: clock.page, animated: false)
        s.play(isRunning)
    }

    func run(_ on: Bool) {
        isRunning = on
        surface?.play(on)
        task?.cancel()
        task = nil
        guard on, !clock.isHeld else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.tick))
                guard !Task.isCancelled, let self else { return }
                self.step()
            }
        }
    }

    private func step() {
        guard let surface, surface.isPageReady else { return }
        clock.pageProgress += Self.tick / max(surface.dwell, 1)
        guard clock.pageProgress >= 1 + Self.tick / 3 else { return }
        let next = (clock.page + 1) % max(clock.pageCount, 1)
        clock.pageProgress = 0
        clock.page = next
        surface.turn(to: next, animated: next > 0)
    }

    /// 手指翻的，或者在玻璃条上拖的
    func hold(at page: Int? = nil) {
        task?.cancel()
        task = nil
        clock.isHeld = true
        if let page, page != clock.page { clock.page = page }
    }

    func resume() {
        if clock.isHeld, clock.pageCount > 1, !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning {
            clock.isHeld = false
            clock.pageProgress = 0
        }
        run(true)
    }
}
