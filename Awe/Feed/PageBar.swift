// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 图集的进度：几张图就分几段，现在这张边放边填。手动翻过以后只标到第几张
struct PageBar: View {
    let clock: PlaybackClock
    var body: some View {
        let count = clock.pageCount
        if count > 1 {
            // 张数多的时候段和缝都收窄
            HStack(spacing: count > 24 ? 1.5 : 3) {
                ForEach(0..<count, id: \.self) { i in
                    // 先压暗再提亮，浅色图上也分得清走过的和没走的
                    Capsule().fill(.black.opacity(0.3)).overlay(.white.opacity(0.22))
                        .overlay(alignment: .leading) { Fill(clock: clock, index: i) }
                        .clipShape(.capsule)
                }
            }
            .frame(height: 3)
            .shadow(color: .black.opacity(0.35), radius: 3)
            .accessibilityElement()
            .accessibilityLabel("第 \(clock.page + 1) 张，共 \(count) 张")
        }
    }

    private struct Fill: View {
        let clock: PlaybackClock
        let index: Int
        var body: some View {
            let part = index < clock.page ? 1 : index > clock.page ? 0 : clock.isHeld ? 1 : min(clock.pageProgress, 1)
            Rectangle().fill(.white)
                .scaleEffect(x: part, anchor: .leading)
                .animation(index == clock.page && !clock.isHeld && part > 0 ? .linear(duration: 0.25) : nil, value: part)
        }
    }
}

/// 玻璃条里的「2/6」
struct PageCount: View {
    let clock: PlaybackClock
    var isLarge = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: isLarge ? 6 : 0) {
            Text("\(clock.page + 1)").font(isLarge ? .title2.weight(.semibold) : .subheadline.weight(.semibold))
            Text(isLarge ? "/ \(clock.pageCount)" : "/\(clock.pageCount)").font(isLarge ? .subheadline : .footnote).foregroundStyle(.white.opacity(0.6))
        }
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.smooth(duration: 0.2), value: clock.page)
        .accessibilityHidden(true)
    }
}
