// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 用户主页底部的直播悬浮条：液态玻璃胶囊 + 三线波浪标 + 直播标题 + 在看人数
struct LiveDock: View {
    let room: LiveRoom
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                LiveWaveBars()
                    // 三线底部跟着文字视觉底部走，不是文字基线以上
                    .alignmentGuide(.lastTextBaseline) { $0[.bottom] - 1.6 }
                Text("用户直播中")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
                if !room.title.isEmpty {
                    Text(room.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                if !room.viewers.isEmpty {
                    Text("\(room.viewers)人在看")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 56)
            .contentShape(.capsule)
            .glassEffect(.regular, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("用户直播中，\(room.title)，\(room.viewers)人在看，点击进入直播间")
    }
}

/// 三根红线：底部固定，高度按正弦连续起伏，相位依次相差 90°
struct LiveWaveBars: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let width: CGFloat = 2.6, gap: CGFloat = 2.8
                let bottom = size.height
                let phases: [Double] = [0, .pi / 2, .pi]
                for (i, phase) in phases.enumerated() {
                    let h = 10 + 3 * sin(2 * .pi * t / 1.2 + phase)
                    let rect = CGRect(x: CGFloat(i) * (width + gap), y: bottom - h, width: width, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.3), with: .color(.brand))
                }
            }
        }
        .frame(width: 13.4, height: 16)
        .accessibilityHidden(true)
    }
}
