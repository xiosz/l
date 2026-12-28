// SPDX-License-Identifier: GPL-3.0-only
import QuartzCore
import UIKit

/// 滚动弹幕。实时调度：只管此刻在屏上的，每条出场后起点和速度就定死，位置由视频时间算出来。
///
/// 长的跑得快、短的跑得慢；轨道满了最多等 2.5 秒，再等不到就不出；跳转后清屏重来。
/// 文字提前在后台画成图，主线程只挪图层；屏上没有东西时不刷新。
public final class DanmakuView: UIView {
    private struct Flying {
        let layer: CALayer
        let width: CGFloat
        let lane: Int
        let born: Double
        /// 点 / 视频秒
        let speed: CGFloat
        let screen: CGFloat
        func x(at t: Double) -> CGFloat { screen - CGFloat(t - born) * speed }
    }

    private static let laneHeight: CGFloat = 32
    /// 同一条轨道上前后两条的最小间距
    private static let gap: CGFloat = 24
    private static let maxDelay = 2.5
    private static let canvas = DispatchQueue(label: "awe.danmaku.render", qos: .userInitiated)

    /// 从视图顶上空出多少再开始排
    public var topInset: CGFloat = 0 { didSet { if topInset != oldValue { setNeedsLayout() } } }

    /// 画面上方有空的时候，画面的上沿在哪：一半行数排在空处，一半排在画面里。没有空处就是 nil
    public var edge: CGFloat? { didSet { if edge != oldValue { setNeedsLayout() } } }

    /// 右边不到屏幕边时，字从透明里出来，不是凭空冒出来
    public var fades = false { didSet { if fades != oldValue { setNeedsLayout() } } }
    private let fade = CAGradientLayer()

    var track: DanmakuTrack? {
        didSet {
            guard track !== oldValue else { return }
            wipe()
            queue = []; queued = []; cursor = 0; lastTime = -1
            clock = DYDanmakuClock()
            setNeedsUpdateProperties()
        }
    }

    private let clip = CALayer()
    private var clock = DYDanmakuClock()
    private var queue: [DYDanmaku] = []
    private var queued = Set<String>()
    private var cursor = 0
    private var flying: [Flying] = []
    private var spare: [CALayer] = []
    private var images: [String: (image: CGImage?, size: CGSize)] = [:]
    private var drawing = Set<String>()
    private var drawnTo = 0
    private var edition = 0
    private var lastShown: [String: Double] = [:]
    private var recent: [Double] = []
    private var lastTime: Double = -1
    private var link: CADisplayLink?
    private var wake = 0
    private var lanes = 0
    private var isOn = true
    /// 设置里要的行数；实际铺几行还要按屏幕高度收（见 lanes）
    private var wantLanes = 4
    private var perSecond = 8
    private var fontSize: CGFloat = 17
    private var strength: CGFloat = 0.95
    private var vertical: CGFloat = 0
    private var tint = DanmakuSettings.Tint.solid(1, 1, 1)

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clip.masksToBounds = true
        layer.addSublayer(clip)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: 外面的变化

    /// 读到的设置和弹幕列表一变，系统会自动再调一次
    public override func updateProperties() {
        super.updateProperties()
        let s = DanmakuSettings.shared
        if fontSize != s.fontSize || strength != s.opacity {
            fontSize = s.fontSize
            strength = s.opacity
            images = [:]; drawing = []; drawnTo = 0; edition &+= 1
        }
        if wantLanes != s.lanes { wantLanes = s.lanes; perSecond = s.perSecond; setNeedsLayout() }
        if vertical != CGFloat(s.vertical) { vertical = CGFloat(s.vertical); setNeedsLayout() }
        if tint != s.color { tint = s.color; images = [:]; drawing = []; drawnTo = 0; edition &+= 1 }
        merge(track?.items ?? [])
        if isOn != s.isOn {
            isOn = s.isOn
            if isOn { rewind(to: clock.now(.now)) } else { wipe() }
        }
        draw()
        run()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // 只占画面上面三分之一；横屏视频的画面矮，至少给两行
        let room = max(bounds.height / 3, min(bounds.height * 0.6, Self.laneHeight * 2 + topInset)) - topInset
        lanes = min(wantLanes, max(Int(room / Self.laneHeight), 0))
        var top = topInset
        if let edge {
            let half = min(wantLanes / 2, Int((edge - topInset) / Self.laneHeight), Int((bounds.height - edge) / 2 / Self.laneHeight))
            if half > 0 { lanes = half * 2; top = edge - CGFloat(half) * Self.laneHeight }
        }
        // 用户上下挪：最多挪到半屏，别挪出画面
        if vertical != 0 {
            let band = CGFloat(lanes) * Self.laneHeight
            top = min(max(top + vertical * bounds.height * 0.5, topInset), max(topInset, bounds.height - band))
        }
        quietly { clip.frame = CGRect(x: 0, y: top, width: bounds.width, height: CGFloat(lanes) * Self.laneHeight)
            fade.frame = clip.bounds
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            fade.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
            fade.locations = [NSNumber(value: 1 - 28 / max(bounds.width, 29)), 1]
            clip.mask = fades ? fade : nil
        }
    }

    public override func didMoveToWindow() { super.didMoveToWindow(); run() }

    /// 播放器每 0.25 秒报一次时间
    func sync(_ time: Double, playing: Bool, rate: Double) {
        let was = clock.playing
        clock.sync(time, playing: playing, rate: rate)
        if was != clock.playing || link == nil { run() }
    }

    func toggled(_ time: Double, playing: Bool, rate: Double) {
        clock.userToggle(time, playing: playing, rate: rate)
        run()
    }

    func seek(_ time: Double, playing: Bool, rate: Double) {
        clock.seek(time, playing: playing, rate: rate)
        rewind(to: time)
        run()
    }

    /// 直播：来一条飞一条
    public func flow(_ chat: LiveChat) {
        track = chat.track
        if let t = chat.track?.elapsed, !clock.playing { clock.userToggle(t, playing: true, rate: 1) }
        run()
    }

    // MARK: 排队

    /// 新到的并进队列，已经在飞的不动，过去的不倒着补
    private func merge(_ items: [DYDanmaku]) {
        let fresh = items.filter { $0.offset.isFinite && $0.offset >= 0 && !$0.id.isEmpty && !queued.contains($0.id) }
        guard !fresh.isEmpty else { return }
        fresh.forEach { queued.insert($0.id) }
        let from = min(cursor < queue.count ? queue[cursor].offset : .infinity, max(lastTime, 0))
        queue = (queue + fresh).sorted { $0.offset == $1.offset ? $0.id < $1.id : $0.offset < $1.offset }
        cursor = queue.firstIndex { $0.offset >= from } ?? queue.count
        drawnTo = 0
        // 直播一开就是几小时，过去的不留
        if cursor > 600 {
            queue.removeFirst(cursor - 200)
            cursor = 200
            queued = Set(queue.map(\.id))
        }
    }

    private func wipe() {
        quietly { flying.forEach { $0.layer.removeFromSuperlayer(); spare.append($0.layer) } }
        flying = []
        recent = []
        lastShown = [:]
        stop()
    }

    private func rewind(to t: Double) {
        wipe()
        cursor = queue.firstIndex { $0.offset >= t } ?? queue.count
        drawnTo = 0
        lastTime = t
        draw()
    }

    // MARK: 逐帧

    private func run() {
        guard isOn, window != nil, clock.playing, !flying.isEmpty || cursor < queue.count else { return stop() }
        guard link == nil else { return }
        let l = CADisplayLink(target: Tick(self), selector: #selector(Tick.fire))
        // 平移 60 帧就够顺，不把屏幕顶在 120 上费电
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stop() { link?.invalidate(); link = nil }

    fileprivate func fire(_ l: CADisplayLink) {
        render(clock.now(Date(timeIntervalSinceNow: max(0, l.targetTimestamp - CACurrentMediaTime()))))
    }

    private func render(_ t: Double) {
        guard bounds.width > 0 else { return }
        // 循环播放回到开头
        if lastTime >= 0, t + 0.5 < lastTime { rewind(to: t); run() }
        lastTime = t
        quietly {
            launch(until: t)
            draw()
            flying.removeAll { f in
                let x = f.x(at: t)
                if x + f.width < 0 { f.layer.removeFromSuperlayer(); spare.append(f.layer); return true }
                let s = f.layer.contentsScale
                f.layer.position = CGPoint(x: (x * s).rounded() / s, y: CGFloat(f.lane) * Self.laneHeight)
                return false
            }
        }
        guard flying.isEmpty else { return }
        // 屏上空了：没有下一条就停，下一条还早就睡到它前面
        guard cursor < queue.count else { return stop() }
        let wait = (queue[cursor].offset - t) / max(clock.rate, 0.1)
        guard wait > 0.4 else { return }
        stop()
        wake &+= 1
        let token = wake
        DispatchQueue.main.asyncAfter(deadline: .now() + wait - 0.15) { [weak self] in
            if let self, token == self.wake { self.run() }
        }
    }

    private func launch(until t: Double) {
        guard lanes > 0 else { return }
        recent.removeAll { t - $0 > 1 }
        while cursor < queue.count, queue[cursor].offset <= t {
            let d = queue[cursor], mine = track?.own.contains(d.id) == true
            if !mine, t - d.offset > Self.maxDelay { cursor += 1; continue }
            let key = d.text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
            // 十秒内同样的话只出一次
            if key.isEmpty || (!mine && lastShown[key].map { d.offset - $0 < 10 } == true) { cursor += 1; continue }
            if !mine, recent.count >= perSecond { return }
            // 表情图还在下载，等它一秒
            if images[d.id] == nil, drawing.contains(d.id), t - d.offset < 1, !Self.codes(d.text).isEmpty { return }
            let picture = picture(of: d), screen = bounds.width
            // 短的过屏 8.5 秒，长的 6 秒
            let travel = 8.5 - 2.5 * Double(min(picture.size.width / max(screen * 0.6, 1), 1))
            let speed = (screen + picture.size.width) / CGFloat(travel)
            guard let lane = freeLane(at: t, speed: speed, screen: screen) else { return }
            let l = spare.popLast() ?? CALayer()
            l.anchorPoint = .zero
            l.contentsScale = traitCollection.displayScale
            l.contents = picture.image
            l.bounds = CGRect(origin: .zero, size: picture.size)
            l.position = CGPoint(x: screen, y: CGFloat(lane) * Self.laneHeight)
            clip.addSublayer(l)
            flying.append(Flying(layer: l, width: picture.size.width, lane: lane, born: t, speed: speed, screen: screen))
            lastShown[key] = d.offset
            recent.append(t)
            cursor += 1
        }
    }

    /// 前一条已经让出右边，而且后面这条在它离屏之前追不上它
    private func freeLane(at t: Double, speed: CGFloat, screen: CGFloat) -> Int? {
        var last = [Flying?](repeating: nil, count: lanes)
        for f in flying where f.lane < lanes && f.born >= last[f.lane]?.born ?? -.infinity { last[f.lane] = f }
        return last.firstIndex { prev in
            guard let prev else { return true }
            let tail = prev.x(at: t) + prev.width
            guard tail + Self.gap <= screen else { return false }
            return speed <= prev.speed || (screen - tail - Self.gap) / (speed - prev.speed) >= tail / prev.speed
        }
    }

    // MARK: 画字

    /// 把接下来几十条先在后台画好
    private func draw() {
        guard isOn, cursor < queue.count, drawnTo < cursor + 20 else { return }
        let from = max(cursor, drawnTo), end = min(queue.count, cursor + 40)
        guard from < end else { return }
        drawnTo = end
        let todo = queue[from..<end].filter { images[$0.id] == nil && !drawing.contains($0.id) }
        guard !todo.isEmpty else { return }
        todo.forEach { drawing.insert($0.id) }
        // 带表情的要等图，别拖着其他的一起等
        let split = todo.partitioned { Self.codes($0.text).isEmpty }
        draw(split.0)
        draw(split.1)
    }

    private func draw(_ todo: [DYDanmaku]) {
        guard !todo.isEmpty else { return }
        let size = fontSize, alpha = strength, scale = traitCollection.displayScale, edition = edition, tint = tint
        Task { [weak self] in
            let emoticons = await Self.emoticons(in: todo.map(\.text))
            let out = await withCheckedContinuation { done in
                Self.canvas.async {
                    done.resume(returning: todo.map { Drawn(id: $0.id, picture: Self.draw($0.text, emoticons, size, alpha, scale, tint, $0.id)) })
                }
            }
            guard let self, edition == self.edition else { return }
            if self.images.count > 400 { self.images = [:] }
            for d in out {
                self.drawing.remove(d.id)
                if self.images[d.id] == nil { self.images[d.id] = d.picture }
            }
        }
    }

    private struct Drawn: @unchecked Sendable { let id: String; let picture: (image: CGImage?, size: CGSize) }

    private func picture(of d: DYDanmaku) -> (image: CGImage?, size: CGSize) {
        if let p = images[d.id] { return p }
        // 没赶上提前画好的：表情图在本地，几 KB 一张，当场读
        let table = Emoticons.shared.urls
        let emoticons = Dictionary(Self.codes(d.text).compactMap { c in
            table[c].flatMap { ImageStore.shared.cached($0, pixels: 96) ?? UIImage(contentsOfFile: $0.path) }.map { (c, $0) }
        }, uniquingKeysWith: { a, _ in a })
        let p = Self.draw(d.text, emoticons, fontSize, strength, traitCollection.displayScale, tint, d.id)
        images[d.id] = p
        return p
    }

    private static func emoticons(in texts: [String]) async -> [String: UIImage] {
        let codes = Set(texts.flatMap(codes))
        guard !codes.isEmpty else { return [:] }
        await Emoticons.shared.ready()
        return await withTaskGroup(of: (String, UIImage?).self) { group in
            for c in codes { if let u = Emoticons.shared.urls[c] { group.addTask { (c, await ImageStore.shared.image(u, pixels: 96)) } } }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    private nonisolated static let code = try! NSRegularExpression(pattern: #"\[[^\[\]\s]{1,12}\]"#)
    private nonisolated static func codes(_ s: String) -> [String] {
        guard s.contains("[") else { return [] }
        return code.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    /// 白字加一层细阴影；[捂脸] 这类代码换成图
    /// id 定调色：随机色由它算出稳定的色相，同一条弹幕颜色不变
    private nonisolated static func hue(_ id: String) -> CGFloat {
        var h: UInt64 = 1469598103934665603
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return CGFloat(h % 1000) / 1000
    }

    private nonisolated static func draw(_ s: String, _ emoticons: [String: UIImage], _ fontSize: CGFloat, _ alpha: CGFloat, _ scale: CGFloat, _ tint: DanmakuSettings.Tint, _ id: String) -> (image: CGImage?, size: CGSize) {
        let rainbow = tint == .rainbow
        let base: UIColor = switch tint {
        case .rainbow: .white
        case .random: UIColor(hue: hue(id), saturation: 0.72, brightness: 1, alpha: 1)
        case .solid: tint.rgb.map { UIColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) } ?? .white
        }
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = CGSize(width: 0, height: 1)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: base.withAlphaComponent(alpha), .shadow: shadow]
        let line = NSMutableAttributedString(string: s.replacingOccurrences(of: "\n", with: " "), attributes: style)
        if !emoticons.isEmpty {
            let text = line.string
            for m in code.matches(in: text, range: NSRange(location: 0, length: line.length)).reversed() {
                guard let image = emoticons[(text as NSString).substring(with: m.range)] else { continue }
                let a = NSTextAttachment(image: image)
                let side = fontSize + 4
                a.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
                line.replaceCharacters(in: m.range, with: NSAttributedString(attachment: a))
            }
        }
        let pad: CGFloat = 3, text = line.size()
        let box = CGSize(width: ceil(text.width) + pad * 2, height: ceil(text.height) + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        return (UIGraphicsImageRenderer(size: box, format: format).image { ctx in
            line.draw(at: CGPoint(x: pad, y: pad))
            // 彩虹：把已经画好的字当蒙版，盖一条横向渐变
            if rainbow {
                ctx.cgContext.setBlendMode(.sourceAtop)
                let hues: [CGFloat] = [0, 0.09, 0.16, 0.33, 0.5, 0.66, 0.82]
                let colors = hues.map { UIColor(hue: $0, saturation: 0.85, brightness: 1, alpha: alpha).cgColor }
                if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                    ctx.cgContext.drawLinearGradient(g, start: CGPoint(x: 0, y: box.height / 2), end: CGPoint(x: box.width, y: box.height / 2), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
        }.cgImage, box)
    }

    private func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// CADisplayLink 会强引用目标，隔一层弱引用
    private final class Tick: NSObject {
        weak var view: DanmakuView?
        init(_ v: DanmakuView) { view = v }
        @MainActor @objc func fire(_ l: CADisplayLink) { if let view { view.fire(l) } else { l.invalidate() } }
    }
}

private extension Array {
    func partitioned(_ yes: (Element) -> Bool) -> ([Element], [Element]) { (filter(yes), filter { !yes($0) }) }
}
