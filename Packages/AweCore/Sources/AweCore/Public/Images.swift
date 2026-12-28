// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import ImageIO
import UIKit

/// 图片只按要显示的大小解码，滚动时不会因为解大图掉帧。
public final class ImageStore: @unchecked Sendable {
    public static let shared = ImageStore()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private var running: [String: Task<UIImage?, Never>] = [:]

    private init() {
        memory.totalCostLimit = 64 * 1024 * 1024
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 120 * 1024 * 1024)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.httpMaximumConnectionsPerHost = 6
        c.httpAdditionalHeaders = DYMedia.headers
        session = URLSession(configuration: c)
    }

    private func key(_ url: URL, _ pixels: Int) -> String { "\(pixels)|\(url.absoluteString)" }

    public func cached(_ url: URL, pixels: Int) -> UIImage? { memory.object(forKey: key(url, pixels) as NSString) }

    /// pixels：长边最多多少像素。key：私信图片的解密密钥，普通图片为空
    public func image(_ url: URL, pixels: Int, key secret: String = "") async -> UIImage? {
        let k = key(url, pixels)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let task = lock.withLock {
            if let t = running[k] { return t }
            let t = Task.detached(priority: .userInitiated) { [session, memory] () -> UIImage? in
                var loaded: Data?
                if url.isFileURL { loaded = try? Data(contentsOf: url) } else {
                    do {
                        let (d, r) = try await session.data(from: url)
                        loaded = d
                        #if DEBUG
                        if (r as? HTTPURLResponse)?.statusCode != 200 { print("DDIMG \((r as? HTTPURLResponse)?.statusCode ?? 0) \(d.count) \(url.absoluteString.prefix(140))") }
                        #endif
                    } catch {
                        #if DEBUG
                        print("DDIMG 失败 \((error as NSError).code) \(url.host ?? "") \(url.path.suffix(40))")
                        #endif
                    }
                }
                guard let raw = loaded, let d = secret.isEmpty ? raw : Self.decrypt(raw, secret),
                      let img = Self.decode(d, pixels) else {
                    #if DEBUG
                    print("DDIMG 解不开 \(loaded?.count ?? -1)字节 头=\(loaded.map { $0.prefix(16).map { String(format: "%02x", $0) }.joined() } ?? "") \(url.path.suffix(30))")
                    #endif
                    return nil
                }
                memory.setObject(img, forKey: k as NSString, cost: Int(img.size.width * img.size.height * 4))
                return img
            }
            running[k] = t
            return t
        }
        let img = await task.value
        lock.withLock { running[k] = nil }
        return img
    }

    /// 私信图片在服务器上是 AES-GCM 密文：前 12 字节 nonce，末 16 字节校验
    static func decrypt(_ data: Data, _ hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0, data.count > 28 else { return nil }
        let bytes = stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(decoding: digits[$0..<$0 + 2], as: UTF8.self), radix: 16) }
        guard bytes.count * 2 == digits.count, [16, 24, 32].contains(bytes.count), let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: bytes))
    }

    /// 发出去的图片统一成 JPEG，长边不超过 2560
    public static func jpeg(_ d: Data, pixels: Int = 2560) -> Data? { decode(d, pixels)?.jpegData(compressionQuality: 0.88) }

    private static func decode(_ d: Data, _ pixels: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
