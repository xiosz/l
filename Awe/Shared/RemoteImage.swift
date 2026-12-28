// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 网络图片。只按 `pixels` 解码，出现时淡入。
struct RemoteImage: View {
    let url: URL?
    var pixels = 480
    /// 私信图片的解密密钥
    var key = ""
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(Color(.tertiarySystemFill))
            .overlay {
                if let shown = image ?? url.flatMap({ ImageStore.shared.cached($0, pixels: pixels) }) {
                    Image(uiImage: shown).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipped()
            .task(id: url) {
                guard let url else { image = nil; return }
                if let hit = ImageStore.shared.cached(url, pixels: pixels) { image = hit; return }
                image = nil
                let loaded = await ImageStore.shared.image(url, pixels: pixels, key: key)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            }
    }
}

struct Avatar: View {
    let url: URL?
    var size: CGFloat = 36
    var body: some View {
        RemoteImage(url: url, pixels: Int(size * 3))
            .frame(width: size, height: size)
            .clipShape(.circle)
    }
}

extension UIImageView {
    /// UIKit 这边的加载：复用时用 tag 防止旧图盖上来
    @MainActor
    func load(_ url: URL?, pixels: Int) {
        let token = url?.hashValue ?? 0
        tag = token
        guard let url else { image = nil; return }
        if let hit = ImageStore.shared.cached(url, pixels: pixels) { image = hit; return }
        image = nil
        Task { [weak self] in
            let loaded = await ImageStore.shared.image(url, pixels: pixels)
            if let self, self.tag == token { self.image = loaded }
        }
    }
}
