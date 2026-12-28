// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 半折时折痕把屏幕分成的两块。坐标从屏幕左上角算起，已经让开折痕本身
struct Fold: Equatable {
    /// 上下两块：立在桌上，像笔记本。左右两块：像翻开的书
    let isTabletop: Bool
    let first: CGRect
    let second: CGRect
}

extension GeometryProxy {
    /// 没有折痕、完全展开、合上时都是空
    var fold: Fold? {
        guard #available(iOS 27.1, *) else { return nil }
        let safe = safeAreaInsets
        let box = CGSize(width: size.width + safe.leading + safe.trailing, height: size.height + safe.top + safe.bottom)
        guard let r = reservedRegions(kind: .division).first(where: \.isActive)?.frame.offsetBy(dx: safe.leading, dy: safe.top), r.width > 0, r.height > 0 else { return nil }
        let fold = r.width > r.height
            ? Fold(isTabletop: true, first: CGRect(x: 0, y: 0, width: box.width, height: r.minY), second: CGRect(x: 0, y: r.maxY, width: box.width, height: box.height - r.maxY))
            : Fold(isTabletop: false, first: CGRect(x: 0, y: 0, width: r.minX, height: box.height), second: CGRect(x: r.maxX, y: 0, width: box.width - r.maxX, height: box.height))
        // 两块都得够用，太偏的折痕不分
        let parts = fold.isTabletop ? [fold.first.height, fold.second.height] : [fold.first.width, fold.second.width]
        return parts.allSatisfy { $0 > 240 } ? fold : nil
    }
}
