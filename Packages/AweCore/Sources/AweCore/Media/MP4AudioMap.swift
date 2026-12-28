// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// MP4 里音轨的位置表：某段时间的声音落在文件的哪些字节里。
/// 只用来判断边下边播的数据到没到，解码交给系统。抖音的视频都是索引在文件头的普通 MP4
struct MP4AudioMap: Sendable {
    private let scale: Double
    /// 媒体时间 = 画面上的时间 + shift。编码器开头垫的那段（HE-AAC 有 0.16 秒）靠它跳过
    private let shift: Double
    private let runs: [(count: Int, delta: Int)]
    private let sizes: [UInt32]
    private let fixedSize: Int
    private let count: Int
    private let chunkOffsets: [Int64]
    private let chunkFirst: [Int]
    let duration: Double

    /// read(偏移, 长度)：读不到就返回空
    init?(read: (Int64, Int) -> Data?) {
        var at: Int64 = 0, found: [UInt8]?
        for _ in 0..<12 {
            guard let h = read(at, 16).map([UInt8].init), h.count == 16 else { return nil }
            var size = Int64(Self.u32(h, 0)), head: Int64 = 8
            if size == 1 { size = Int64(bitPattern: Self.u64(h, 8)); head = 16 }
            guard size >= head else { return nil }
            if Self.name(h, 4) == "moov" {
                guard size < 64 << 20, let d = read(at + head, Int(size - head)), d.count == Int(size - head) else { return nil }
                found = [UInt8](d)
                break
            }
            at += size
        }
        guard let m = found else { return nil }
        let top = Self.boxes(m, 0..<m.count)
        let movieScale = top.first { $0.name == "mvhd" }.map { Double(Self.u32(m, $0.body.lowerBound + (m[$0.body.lowerBound] == 1 ? 20 : 12))) } ?? 1000
        for trak in top where trak.name == "trak" {
            let inside = Self.boxes(m, trak.body)
            guard let mdia = inside.first(where: { $0.name == "mdia" }) else { continue }
            let media = Self.boxes(m, mdia.body)
            guard let hdlr = media.first(where: { $0.name == "hdlr" }), hdlr.body.count >= 12, Self.name(m, hdlr.body.lowerBound + 8) == "soun",
                  let mdhd = media.first(where: { $0.name == "mdhd" }), let minf = media.first(where: { $0.name == "minf" }),
                  let stbl = Self.boxes(m, minf.body).first(where: { $0.name == "stbl" }) else { continue }
            let scale = Double(Self.u32(m, mdhd.body.lowerBound + (m[mdhd.body.lowerBound] == 1 ? 20 : 12)))
            let tables = Self.boxes(m, stbl.body)
            func table(_ n: String) -> Range<Int>? { tables.first { $0.name == n }?.body }
            guard scale > 0, let stts = table("stts"), let stsc = table("stsc"), let stsz = table("stsz"), let stco = table("stco") ?? table("co64") else { return nil }
            let wide = table("stco") == nil

            var runs: [(count: Int, delta: Int)] = []
            for i in 0..<Int(Self.u32(m, stts.lowerBound + 4)) {
                let o = stts.lowerBound + 8 + i * 8
                guard o + 8 <= stts.upperBound else { return nil }
                runs.append((Int(Self.u32(m, o)), Int(Self.u32(m, o + 4))))
            }
            let fixed = Int(Self.u32(m, stsz.lowerBound + 4)), count = Int(Self.u32(m, stsz.lowerBound + 8))
            var sizes: [UInt32] = []
            if fixed == 0 {
                guard stsz.lowerBound + 12 + count * 4 <= stsz.upperBound else { return nil }
                sizes.reserveCapacity(count)
                for i in 0..<count { sizes.append(Self.u32(m, stsz.lowerBound + 12 + i * 4)) }
            }
            let chunks = Int(Self.u32(m, stco.lowerBound + 4))
            guard stco.lowerBound + 8 + chunks * (wide ? 8 : 4) <= stco.upperBound, chunks > 0, count > 0 else { return nil }
            var offsets: [Int64] = []
            offsets.reserveCapacity(chunks)
            for i in 0..<chunks {
                let o = stco.lowerBound + 8 + i * (wide ? 8 : 4)
                offsets.append(wide ? Int64(bitPattern: Self.u64(m, o)) : Int64(Self.u32(m, o)))
            }
            // 每个 chunk 里有几包：stsc 是「从第几个 chunk 起，每个 chunk 几包」
            var per: [(first: Int, n: Int)] = []
            for i in 0..<Int(Self.u32(m, stsc.lowerBound + 4)) {
                let o = stsc.lowerBound + 8 + i * 12
                guard o + 12 <= stsc.upperBound else { return nil }
                per.append((Int(Self.u32(m, o)) - 1, Int(Self.u32(m, o + 4))))
            }
            guard !per.isEmpty else { return nil }
            var first: [Int] = [], sample = 0, k = 0
            first.reserveCapacity(chunks)
            for c in 0..<chunks {
                while k + 1 < per.count, per[k + 1].first <= c { k += 1 }
                first.append(sample)
                sample += per[k].n
            }
            // 编辑表：开头空一段，或者从媒体的某一刻开始
            var delay = 0.0, start = 0.0
            if let edts = inside.first(where: { $0.name == "edts" }), let elst = Self.boxes(m, edts.body).first(where: { $0.name == "elst" })?.body {
                let v1 = m[elst.lowerBound] == 1
                for i in 0..<Int(Self.u32(m, elst.lowerBound + 4)) {
                    let o = elst.lowerBound + 8 + i * (v1 ? 20 : 12)
                    guard o + (v1 ? 20 : 12) <= elst.upperBound else { break }
                    let length = v1 ? Double(Self.u64(m, o)) : Double(Self.u32(m, o))
                    let time = v1 ? Int64(bitPattern: Self.u64(m, o + 8)) : Int64(Int32(bitPattern: Self.u32(m, o + 4)))
                    if time < 0 { delay += length / movieScale } else { start = Double(time) / scale; break }
                }
            }
            self.scale = scale
            self.runs = runs
            self.sizes = sizes
            fixedSize = fixed
            self.count = min(count, sample)
            chunkOffsets = offsets
            chunkFirst = first
            shift = start - delay
            duration = Double(runs.reduce(0) { $0 + $1.count * $1.delta }) / scale - shift
            return
        }
        return nil
    }

    /// 这段时间的声音（前后各多带几包）在文件里从哪到哪
    func bytes(from: Double, to: Double) -> Range<Int64>? {
        guard count > 0, to > from else { return nil }
        let a = max(sample(at: from + shift) - 4, 0), b = min(sample(at: to + shift) + 2, count - 1)
        guard a <= b else { return nil }
        let lo = offset(of: a), hi = offset(of: b) + Int64(fixedSize > 0 ? fixedSize : Int(sizes[b]))
        return lo < hi ? lo..<hi : nil
    }

    private func sample(at media: Double) -> Int {
        var t = Int64((media * scale).rounded(.down)), i = 0
        guard t > 0 else { return 0 }
        for r in runs {
            let span = Int64(r.count) * Int64(r.delta)
            if t < span { return min(i + Int(t / Int64(max(r.delta, 1))), count - 1) }
            t -= span
            i += r.count
        }
        return count - 1
    }

    private func offset(of i: Int) -> Int64 {
        var lo = 0, hi = chunkFirst.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if chunkFirst[mid] <= i { lo = mid } else { hi = mid - 1 }
        }
        var o = chunkOffsets[lo]
        if fixedSize > 0 { o += Int64((i - chunkFirst[lo]) * fixedSize) } else { for k in chunkFirst[lo]..<i { o += Int64(sizes[k]) } }
        return o
    }

    // MARK: 读盒子

    private static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
    }
    private static func u64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(u32(b, o)) << 32 | UInt64(u32(b, o + 4)) }
    private static func name(_ b: [UInt8], _ o: Int) -> String {
        guard o >= 0, o + 4 <= b.count else { return "" }
        return String(decoding: b[o..<(o + 4)], as: UTF8.self)
    }

    private static func boxes(_ b: [UInt8], _ range: Range<Int>) -> [(name: String, body: Range<Int>)] {
        var out: [(String, Range<Int>)] = [], p = range.lowerBound
        while p + 8 <= range.upperBound {
            var size = Int(u32(b, p)), head = 8
            if size == 1 { size = Int(truncatingIfNeeded: u64(b, p + 8)); head = 16 } else if size == 0 { size = range.upperBound - p }
            guard size >= head, p + size <= range.upperBound else { break }
            out.append((name(b, p + 4), (p + head)..<(p + size)))
            p += size
        }
        return out
    }
}
