// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Observation

/// 一个直播间的播放
@MainActor
@Observable
public final class LivePlayer {
    public private(set) var isWaiting = true
    public private(set) var error: String?
    /// 画面的真实尺寸，出第一帧之前是空的
    public private(set) var size: CGSize?
    @ObservationIgnored private let engine = DYLiveFLV()
    public var layer: CALayer { engine.layer }

    public init() {
        engine.onSize = { [weak self] in self?.size = $0 }
        engine.onState = { [weak self] s in
            self?.isWaiting = s == .waiting
            if s == .failed { self?.error = "直播已结束或线路不可用" }
        }
    }

    public func open(_ room: LiveRoom) async {
        error = nil
        isWaiting = true
        do {
            let r = try await AweClient.shared.resolve(room)
            try Task.checkCancellation()
            guard !r.streams.isEmpty else { throw AweError.failed("直播已结束") }
            AudioSession.activate()
            engine.open(r.streams)
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription; isWaiting = false }
    }

    /// 暂时停住，恢复时直接跳到最新的画面
    public func setSuspended(_ on: Bool) { engine.hold(on) }
    public func close() {
        engine.close()
        size = nil
        isWaiting = true
    }
}
