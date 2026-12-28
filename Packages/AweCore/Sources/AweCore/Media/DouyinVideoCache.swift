// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import Foundation

/// 看完整条的视频留在本地，再看不走流量。按最近使用淘汰，只有体积一条规则。
/// （DouDuo 原版还管着离线视频库、成批预缓存和启动池，这里都不需要。）
enum DYVideoCache {
    static let limit = 10
    static let sizeKey = "awe_video_cache_mb"
    static var maxBytes: Int {
        let mb = UserDefaults.standard.integer(forKey: sizeKey)
        return (mb > 0 ? mb : 500) * 1024 * 1024
    }

    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("videos", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private static let queue = DispatchQueue(label: "awe.video-cache", qos: .utility)

    static func fileURL(_ id: String) -> URL { dir.appendingPathComponent("\(id).mp4") }

    static func localURL(_ id: String) -> URL? {
        let f = fileURL(id)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// 边下边播拼齐的整条：硬链接进来，不多占空间
    static func adoptStreamed(_ item: DYAweme, file: URL, bytes: Int) {
        queue.async {
            let to = fileURL(item.id)
            if !FileManager.default.fileExists(atPath: to.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? FileManager.default.linkItem(at: file, to: to)
            }
            DYStreamStore.shared.dropPartial(item.id)
            trimNow()
        }
    }

    static func touch(_ id: String) {
        queue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL(id).path)
        }
    }

    static func trim() { queue.async { trimNow() } }

    private static func trimNow() {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys))) ?? []
        let rows = files.compactMap { f -> (URL, Date, Int)? in
            guard let v = try? f.resourceValues(forKeys: keys) else { return nil }
            return (f, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var total = 0
        for r in rows {
            total += r.2
            if total > maxBytes { try? fm.removeItem(at: r.0) }
        }
    }

    static func usedBytes() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
