// SPDX-License-Identifier: GPL-3.0-only
import AVKit
import AweCore

/// 清屏看视频时回桌面，画面缩成系统的小窗接着放。只在清屏里开着，退出清屏就是普通的回桌面
@MainActor
final class PiP: NSObject, @MainActor AVPictureInPictureControllerDelegate {
    private var controller: AVPictureInPictureController?
    private weak var layer: AVPlayerLayer?
    /// 小窗开着，或者正在打开
    private(set) var isOpen = false
    private var isReturning = false
    /// 在桌面上把小窗关掉了
    var onClose: (() -> Void)?

    /// 跟着现在这条的画面。nil 是不用小窗
    func follow(_ new: AVPlayerLayer?) {
        guard !isOpen, new !== layer || (new != nil) != (controller != nil) else { return }
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.delegate = nil
        controller = nil
        layer = new
        guard let new else { return }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return AweClient.log("DDPIP 这台设备不支持小窗") }
        controller = AVPictureInPictureController(playerLayer: new)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }

    /// 回到 App 了，小窗飞回原来的地方
    func comeBack() {
        guard isOpen else { return }
        isReturning = true
        controller?.stopPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ c: AVPictureInPictureController) { isOpen = true; isReturning = false; AweClient.log("DDPIP 打开") }
    func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        isOpen = false
        AweClient.log("DDPIP 打不开 \(error.localizedDescription)")
        onClose?()
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        isOpen = false
        AweClient.log("DDPIP 关了 回来=\(isReturning)")
        if !isReturning { onClose?() }
        isReturning = false
    }
    func pictureInPictureController(_ c: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        // 页面一直在原处
        isReturning = true
        done(true)
    }
}
