// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 只读的 zip：够解抖音的资源包（不压缩和 deflate 两种）。包来自网络，偏移和大小都先核对再用
struct Zip {
    private struct Entry { let method: Int, packed: Int, size: Int, offset: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]

    init?(_ d: Data) {
        data = Data(d)
        // 目录的位置记在文件末尾，后面最多跟 64 KB 注释
        guard data.count >= 22, let end = stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1).first(where: { int($0, 4) == 0x0605_4b50 }),
              let count = int(end + 10, 2), var at = int(end + 16, 4) else { return nil }
        for _ in 0..<count {
            guard int(at, 4) == 0x0201_4b50, let method = int(at + 10, 2), let packed = int(at + 20, 4), let size = int(at + 24, 4),
                  let name = int(at + 28, 2), let extra = int(at + 30, 2), let note = int(at + 32, 2), let offset = int(at + 42, 4),
                  let bytes = slice(at + 46, name) else { return nil }
            entries[String(decoding: bytes, as: UTF8.self)] = Entry(method: method, packed: packed, size: size, offset: offset)
            at += 46 + name + extra + note
        }
    }

    func file(_ name: String, limit: Int = 4 << 20) -> Data? {
        guard let e = entries[name], e.size <= limit, int(e.offset, 4) == 0x0403_4b50, let n = int(e.offset + 26, 2), let x = int(e.offset + 28, 2),
              let packed = slice(e.offset + 30 + n + x, e.packed) else { return nil }
        switch e.method {
        case 0: return packed
        // 系统的 .zlib 就是不带头的 deflate，跟 zip 里存的一样
        case 8:
            guard let out = try? (packed as NSData).decompressed(using: .zlib) as Data, out.count == e.size else { return nil }
            return out
        default: return nil
        }
    }

    private func slice(_ at: Int, _ n: Int) -> Data? { at >= 0 && n >= 0 && at + n <= data.count ? data.subdata(in: at..<at + n) : nil }
    private func int(_ at: Int, _ n: Int) -> Int? { slice(at, n)?.reversed().reduce(0) { $0 << 8 | Int($1) } }
}
