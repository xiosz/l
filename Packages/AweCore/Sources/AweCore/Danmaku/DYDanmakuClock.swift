// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 弹幕时钟：播放器每 0.25 秒报一次进度，弹幕按帧插值出「现在」的视频时间，否则位置一跳一跳。
/// 播放器报一次就校准一次（锚点 = 报的时间 + 报的时刻），中间按播放速率往前推。
struct DYDanmakuClock {
    var anchorTime: Double = 0
    var anchorDate = Date()
    var rate: Double = 1
    var playing = false
    /// 微调速率（±8%）：跟播放器对不上时不再把位置往回拽，而是让弹幕稍快/稍慢一点点追上。
    /// 原来每 0.25 秒把锚点拉回一次 → 弹幕每秒往回抖 4 下（实测平稳时偏差 20～90ms），看着不顺。
    var slew: Double = 0
    /// 快进/拖动后的「冷静期」：播放器在重建音频、缓冲，报上来的时间与暂停状态在抖，只做平滑追赶不硬跳
    var settleUntil = Date.distantPast
    /// 用户每跳转一次 +1：弹幕层看到变化就清屏、从新位置重新出（抖音同款）
    var epoch = 0

    func now(_ d: Date) -> Double {
        playing ? anchorTime + d.timeIntervalSince(anchorDate) * rate * (1 + slew) : anchorTime
    }

    /// 用户主动跳转（拖进度、快进/快退）：直接对齐到目标，并进入冷静期
    mutating func seek(_ t: Double, playing p: Bool, rate r: Double) {
        anchorTime = t; anchorDate = Date(); playing = p; rate = r; slew = 0
        settleUntil = Date().addingTimeInterval(2.5)
        epoch += 1
    }

    /// 用户点了暂停/播放：立刻生效
    mutating func userToggle(_ t: Double, playing p: Bool, rate r: Double) {
        settleUntil = .distantPast
        anchorTime = t; anchorDate = Date(); playing = p; rate = r; slew = 0
    }

    mutating func sync(_ t: Double, playing p: Bool, rate r: Double) {
        let now = Date()
        let predicted = self.now(now)
        let err = t - predicted
        let settling = now < settleUntil
        // 冷静期里播放器短暂报「暂停」（缓冲）不跟着停；其余情况状态/倍速变了就硬对齐
        let pausedBlip = settling && !p && playing
        let stateChanged = !pausedBlip && (p != playing || r != rate)
        let hardLimit = settling ? 1.5 : 0.35
        if stateChanged || !playing || abs(err) > hardLimit {
            anchorTime = t; anchorDate = now; slew = 0
            if !pausedBlip { playing = p }
            rate = r
            return
        }
        // 连续：位置不跳，只在 1 秒内用 ±8% 的速率把偏差追平
        anchorTime = predicted; anchorDate = now
        slew = max(-0.08, min(0.08, err / max(rate, 0.25)))
        if settling, abs(err) < 0.1 { settleUntil = .distantPast }
        rate = r
    }
}
