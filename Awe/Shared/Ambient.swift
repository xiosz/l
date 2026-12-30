// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import CoreImage
import SwiftUI

/// 视频放不满时的底：封面缩到很小再放大，只剩颜色。算一次就是一张图，滚动和播放时没有额外开销
final class AmbientView: UIView {
    /// 还没有封面时的底色
    static let base = UIColor.page.resolvedColor(with: .init(userInterfaceStyle: .dark))
    private let image = UIImageView()
    private var key: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        image.contentMode = .scaleAspectFill
        addSubview(image)
        clipsToBounds = true
        backgroundColor = Self.base
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() { super.layoutSubviews(); image.frame = bounds.insetBy(dx: -40, dy: -40) }

    /// 新颜色算好了才换，中间不闪回底色。blur 是模糊度 0~1，默认三成
    func show(_ u: URL?, blur: CGFloat = 0.3) {
        guard let u else { return }
        let k = "\(u.absoluteString)|\(blur)"
        guard k != key else { return }
        key = k
        Task { [weak self] in
            var small: UIImage?
            for wait in [0, 1, 4] where small == nil {
                try? await Task.sleep(for: .seconds(wait))
                guard self?.key == k else { return }
                small = await ImageStore.shared.image(u, pixels: 64)
            }
            guard let small else { return }
            let soft = await Task.detached(priority: .utility) { Self.soften(small, blur: blur) }.value
            guard let self, self.key == k else { return }
            UIView.transition(with: self.image, duration: 0.35, options: [.transitionCrossDissolve, .allowUserInteraction]) { self.image.image = soft }
        }
    }

    // 直接在 sRGB 数值上算，亮度才好控制
    nonisolated private static let context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])

    /// 不管封面是黑是白，出来的平均亮度都差不多：暗的提亮到看得出颜色，亮的压到白字清楚
    nonisolated private static func soften(_ img: UIImage, blur: CGFloat) -> UIImage? {
        guard let input = CIImage(image: img) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let mean = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: input.extent)])
        context.render(mean, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let c = px.prefix(3).map { CGFloat($0) / 255 }
        let light = max(0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2], 0.02)
        let gain = min(0.23 / light, 4), keep = 0.6
        // 模糊度按比例换算：满格 sigma 30，八成五就是 25.5（图本身只有 64 像素宽，已经很糊）
        let out = input.clampedToExtent().applyingGaussianBlur(sigma: Double(min(max(blur, 0), 1)) * 30).cropped(to: input.extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gain * keep, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain * keep, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain * keep, w: 0),
                "inputBiasVector": CIVector(x: c[0] * gain * (1 - keep), y: c[1] * gain * (1 - keep), z: c[2] * gain * (1 - keep), w: 0),
            ])
        return context.createCGImage(out, from: input.extent).map { UIImage(cgImage: $0) }
    }
}

struct Ambient: UIViewRepresentable {
    let url: URL?
    func makeUIView(context: Context) -> AmbientView { AmbientView() }
    func updateUIView(_ v: AmbientView, context: Context) { v.show(url) }
}
