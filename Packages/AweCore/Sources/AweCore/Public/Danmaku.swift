// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation

@MainActor
@Observable
public final class DanmakuSettings {
    /// 弹幕颜色：取色器选的单色，或随机一条一色、彩虹渐变
    public enum Tint: Equatable, Sendable {
        case solid(Double, Double, Double)
        case random
        case rainbow
        /// 单色才有；随机、彩虹返回 nil
        public var rgb: (Double, Double, Double)? {
            if case .solid(let r, let g, let b) = self { return (r, g, b) }
            return nil
        }
    }

    public enum ColorMode: Int, Sendable { case solid, random, rainbow }

    /// 0xRRGGBB 和 0...1 三元组互转
    public static func unpack(_ hex: Int) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }
    public static func pack(_ r: Double, _ g: Double, _ b: Double) -> Int {
        func q(_ v: Double) -> Int { min(max(Int((v * 255).rounded()), 0), 255) }
        return (q(r) << 16) | (q(g) << 8) | q(b)
    }

    public static let shared = DanmakuSettings()
    public static let fontSizes: ClosedRange<Double> = 14...20
    public static let opacities: ClosedRange<Double> = 0.3...1
    /// 弹幕band 上下挪：-1 最上，1 最下
    public static let verticals: ClosedRange<Double> = -1...1
    /// 弹幕占多少行（挤不下会按屏幕再收）
    public static let laneRange = 1...10

    public var isOn: Bool { didSet { save(isOn, "danmaku") } }
    /// 显示多少行弹幕
    public var lanes: Int { didSet { save(lanes, "danmaku.lanes") } }
    /// 行数越多，允许的流量越大
    var perSecond: Int { max(lanes * 2, 2) }
    public var fontSize: Double { didSet { save(fontSize, "danmaku.size") } }
    public var opacity: Double { didSet { save(opacity, "danmaku.opacity") } }
    public var vertical: Double { didSet { save(vertical, "danmaku.vertical") } }
    /// 取色器选的单色，打包成 0xRRGGBB 存着；切到随机/彩虹再切回来还是它
    public var solidColor: Int { didSet { save(solidColor, "danmaku.solid") } }
    public var colorMode: ColorMode { didSet { save(colorMode.rawValue, "danmaku.colormode") } }
    /// 真正拿来画的颜色
    public var color: Tint {
        switch colorMode {
        case .solid: let c = Self.unpack(solidColor); return .solid(c.0, c.1, c.2)
        case .random: return .random
        case .rainbow: return .rainbow
        }
    }

    private init() {
        let d = UserDefaults.standard
        isOn = d.object(forKey: "danmaku") as? Bool ?? true
        // 新键没有就从老的 density(0/1/2) 迁过来，再没有默认 4 行
        lanes = (d.object(forKey: "danmaku.lanes") as? Int) ?? (d.object(forKey: "danmaku.density") as? Int).map { [2, 4, 6][min(max($0, 0), 2)] } ?? 4
        fontSize = d.object(forKey: "danmaku.size") as? Double ?? 17
        opacity = d.object(forKey: "danmaku.opacity") as? Double ?? 0.95
        vertical = d.object(forKey: "danmaku.vertical") as? Double ?? 0
        solidColor = d.object(forKey: "danmaku.solid") as? Int ?? 0xFFFFFF
        colorMode = (d.object(forKey: "danmaku.colormode") as? Int).flatMap(ColorMode.init) ?? .solid
    }

    private func save(_ v: Any, _ key: String) { UserDefaults.standard.set(v, forKey: key) }
}

/// 一条视频的弹幕。看到哪里拉到哪里：接口一次给半分钟左右，快播到头了再要下一段。
@MainActor
@Observable
final class DanmakuTrack {
    private(set) var items: [DYDanmaku] = []
    /// 自己刚发的，不去重也不限流
    @ObservationIgnored private(set) var own: Set<String> = []
    @ObservationIgnored private let id: String
    @ObservationIgnored private let length: Double
    @ObservationIgnored private var covered: [ClosedRange<Double>] = []
    @ObservationIgnored private var loading = false
    @ObservationIgnored private var notBefore = Date.distantPast
    @ObservationIgnored private var failures = 0

    init(_ post: Post) { id = post.id; length = max(post.duration, 15) }

    // MARK: 直播

    /// 直播没有进度，用进房后过了多久当时间
    @ObservationIgnored private let started = Date.now
    var elapsed: Double { Date.now.timeIntervalSince(started) }
    init(live room: LiveRoom) { id = room.id; length = 0 }

    func push(_ lines: [(id: String, text: String)]) {
        let now = elapsed
        items = (items + lines.enumerated().map { DYDanmaku(id: $1.id, text: $1.text, offset: now + 0.15 * Double($0)) }).suffix(100)
    }

    // MARK: 视频


    func need(at t: Double) {
        guard !loading, failures < 3, Date.now >= notBefore else { return }
        var from = max(t - 1, 0)
        if let r = covered.first(where: { $0.contains(t) }) {
            guard r.upperBound < length - 0.5, r.upperBound - t < 12 else { return }
            from = r.upperBound
        }
        guard from < length else { return }
        loading = true
        let to = min(from + 30, length)
        Task {
            defer { loading = false }
            do {
                let got = try await AweClient.shared.bridge.danmakuWindow(id, startMs: Int(from * 1000), endMs: Int(to * 1000), durationMs: Int(length * 1000))
                failures = 0
                notBefore = .now + 0.6
                // 一段里太多时服务端会截断，从实际给到的地方接着要，但至少往前走 5 秒
                let reached = got.last.map { max(min($0.offset + 0.5, to), min(from + 5, to)) } ?? to
                cover(from...max(reached, from))
                let known = Set(items.map(\.id)), fresh = got.filter { !known.contains($0.id) }
                if !fresh.isEmpty { items += fresh }
                DYLiveModel.log("DDDM \(id) \(Int(from))-\(Int(reached))s/\(Int(length)) +\(fresh.count) total=\(items.count)")
            } catch {
                failures += 1
                notBefore = .now + 8
                DYLiveModel.log("DDDM \(id) failed \(error)")
            }
        }
    }

    private func cover(_ r: ClosedRange<Double>) {
        var r = r
        covered.removeAll { c in
            guard c.overlaps(r) else { return false }
            r = min(c.lowerBound, r.lowerBound)...max(c.upperBound, r.upperBound)
            return true
        }
        covered.append(r)
    }

    func add(own d: DYDanmaku) { own.insert(d.id); items.append(d) }
}
