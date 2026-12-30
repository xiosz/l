// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import AweCore
import UIKit

/// 只负责显示画面。换播放器时新画面叠在旧画面上面，等它真有帧了才撤掉旧的，所以不会黑一下。
final class VideoView: UIView, PlayerSurface {
    private var layers: [AVPlayerLayer] = []
    private var ready: NSKeyValueObservation?
    /// 现在显示的那一层，小窗要跟着它
    var current: AVPlayerLayer? { layers.last }
    var onSwap: (() -> Void)?
    var gravity: AVLayerVideoGravity = .resizeAspect {
        didSet { if gravity != oldValue { layers.forEach { $0.videoGravity = gravity } } }
    }

    func show(_ player: AVPlayer?) {
        guard let player else {
            ready = nil
            // 画面层只有一份，可能已经给了别的页
            if stream?.superlayer === layer { stream?.removeFromSuperlayer() }
            stream = nil
            layers.forEach { $0.player = nil; $0.removeFromSuperlayer() }
            layers = []
            return
        }
        if layers.last?.player === player { return }
        let l = AVPlayerLayer(player: player)
        l.videoGravity = gravity
        l.frame = bounds
        layer.addSublayer(l)
        layers.append(l)
        ready = l.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak l] _, _ in
            DispatchQueue.main.async {
                guard let self, let l, l.isReadyForDisplay, self.layers.last === l else { return }
                self.layers.dropLast().forEach { $0.player = nil; $0.removeFromSuperlayer() }
                self.layers = [l]
                self.onSwap?()
            }
        }
    }

    private weak var stream: CALayer?

    func show(live l: CALayer) {
        show(nil)
        stream = l
        l.frame = bounds
        // 流里的直播卡片按比例留边，不铺满裁切（横屏直播才不会「太大」）；直播间是另一条路，不受影响
        (l as? AVSampleBufferDisplayLayer)?.videoGravity = .resizeAspect
        layer.addSublayer(l)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 跟着评论面板缩放时不要隐式动画，否则画面会慢半拍
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.forEach { $0.frame = bounds }
        if stream?.superlayer === layer { stream?.frame = bounds }
        CATransaction.commit()
    }
}
