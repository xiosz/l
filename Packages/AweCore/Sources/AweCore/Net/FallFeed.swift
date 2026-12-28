// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 抖音 App 自己的瀑布流：搜索页「猜你想看」、首页双列用的都是它。
/// 返回 protobuf。这里只取图文，只解用得上的字段。
enum FallFeed {
    @MainActor private static var round = 0

    static func notes(batches: Int = 3) async throws -> [DYAweme] {
        let rounds = await MainActor.run { round += batches; return (round - batches + 1)...round }
        return try await AppFeed.batches(rounds, fetch)
    }

    @Sendable private static func fetch(_ round: Int) async throws -> [DYAweme] {
        let (data, r) = try await AppFeed.get("/aweme/v2/fall/feed/", round: round)
        guard r.mimeType?.contains("protobuf") == true else { throw DYError.blocked("瀑布流没有返回内容") }
        let items = Proto(data).all(5).map(Proto.init)
        let notes = items.compactMap(note)
        DYLiveModel.log("DDFALL round=\(round) 作品=\(items.count) 图文=\(notes.count) \(data.count / 1024)KB")
        return notes
    }

    /// 一张图有好几个地址。结尾是 .image 的是抖音自己的 VVIC 格式（H.266），系统解不开，不能用
    private static func picture(_ p: Proto) -> String? {
        let all = (p.texts(2) + p.texts(3)).filter { $0.hasPrefix("http") }
        // heic 比 jpeg 小一半多，先用它
        for kind in ["heic", "jpeg", "jpg", "webp", "png"] {
            if let hit = all.first(where: { URL(string: $0)?.pathExtension.lowercased() == kind }) { return hit }
        }
        return nil
    }

    private static func note(_ a: Proto) -> DYAweme? {
        guard a.int(30) == 68, let id = a.text(1), let who = a.message(4) else { return nil }
        let pictures = a.all(180).map(Proto.init)
        let urls = pictures.compactMap(picture)
        guard let first = pictures.first, !urls.isEmpty, urls.count == pictures.count else { return nil }
        // 实况照片带一段短片，没有的留空
        let clips = pictures.map { $0.message(8)?.message(1)?.texts(2).first ?? "" }
        let stats = a.message(10), sound = a.message(5)
        return DYAweme(id: id, desc: a.text(2) ?? "", width: Double(first.int(6) ?? 0), height: Double(first.int(5) ?? 0), duration: 0, play: nil, cover: urls[0],
                       images: urls, liveVideos: clips.contains { !$0.isEmpty } ? clips : nil,
                       author: .init(name: who.text(3) ?? "", avatar: who.message(7)?.texts(2).first, secUid: who.text(191), uid: who.text(1)),
                       stats: .init(digg: stats?.int(3) ?? 0, comment: stats?.int(2) ?? 0, collect: stats?.int(11) ?? 0, share: stats?.int(6) ?? 0),
                       music: sound?.text(3) ?? "", musicURL: sound?.message(10)?.texts(2).first, isCollect: nil, awemeType: 68,
                       publishedAt: a.int(3).map(TimeInterval.init))
    }
}

/// 最小的 protobuf 读取：按字段号取值，不需要定义文件。数据坏了就当没有这个字段
private struct Proto {
    private var fields: [Int: [Value]] = [:]
    private enum Value { case number(UInt64), bytes(Data) }

    init(_ data: Data) {
        let d = [UInt8](data)
        var i = 0
        func varint() -> UInt64? {
            var out: UInt64 = 0, shift: UInt64 = 0
            while i < d.count, shift < 64 {
                let b = d[i]
                i += 1
                out |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return out }
                shift += 7
            }
            return nil
        }
        while i < d.count {
            guard let key = varint(), key >> 3 > 0, key >> 3 < 100_000 else { return }
            let field = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let v = varint() else { return }
                fields[field, default: []].append(.number(v))
            case 1: i += 8
            case 5: i += 4
            case 2:
                guard let n = varint(), n <= UInt64(d.count - i) else { return }
                fields[field, default: []].append(.bytes(Data(d[i..<(i + Int(n))])))
                i += Int(n)
            default: return
            }
        }
    }

    func all(_ f: Int) -> [Data] { (fields[f] ?? []).compactMap { if case .bytes(let d) = $0 { d } else { nil } } }
    func int(_ f: Int) -> Int? { if case .number(let n)? = fields[f]?.last { Int(truncatingIfNeeded: n) } else { nil } }
    func message(_ f: Int) -> Proto? { all(f).first.map(Proto.init) }
    func texts(_ f: Int) -> [String] { all(f).compactMap { String(data: $0, encoding: .utf8) } }
    func text(_ f: Int) -> String? { texts(f).first }
}
