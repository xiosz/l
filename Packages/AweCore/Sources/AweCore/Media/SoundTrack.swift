// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import os

/// 一条视频的声音。
///
/// 系统播放器只要自己带着声音，每次改速度都会连画面一起停 50 毫秒以上：静音、换变速算法都一样，
/// 系统的声音渲染器（AVSampleBufferAudioRenderer）也一样。只放画面时改速度是立刻的。
/// 所以播放器只放画面，声音在这里读同一个文件、自己变速、自己出声，跟着画面的时钟走：
/// 时钟停它就停，时钟变速它就跟着变（变速单元是连续调的，不断声），时钟跳了（拖进度、重播）就从新位置接着出。
/// 外面只用告诉它跟哪个时钟，暂停、倍速、拖进度都不用另外通知。
/// 回桌面以后系统会停掉只有画面的播放器，这时它自己走时间（lead）：数据没到就停着等，到了接着走。
final class SoundTrack: @unchecked Sendable {
    struct Source: Sendable {
        let url: URL
        /// 边下边播的缓存文件没有扩展名，要告诉系统这是什么
        var mime: String?
        /// 这段字节到没到。整条都在本地的不用管
        var has: (@Sendable (Range<Int64>) -> Bool)?
    }

    static let sampleRate = 44100.0
    private static let block = 256
    /// 出口里备多少帧（60 毫秒）
    private static let reserve = 2646

    /// 同一时刻只有一条在出声，共用一条队列和一个出口
    private static let queue = DispatchQueue(label: "awe.sound", qos: .userInteractive)
    private static let out = Output()
    nonisolated(unsafe) private static weak var current: SoundTrack?
    #if DEBUG
    nonisolated(unsafe) static var log: (@Sendable (String) -> Void)?
    #endif

    private let source: Source
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let map: MP4AudioMap
    private let stretcher: Stretcher

    // 以下都只在队列上碰
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// 刚开的这一段读出过东西
    private var readSome = false
    /// 读坏了，过一会儿再试
    private var retryAt = 0.0
    private var timebase: CMTimebase?
    /// 自己走时间用的钟，和这时想要的快慢。钟停着而 wanted 大于 0，就是在等数据
    private let own: CMTimebase
    private var wanted: Float = 0
    private var timer: DispatchSourceTimer?
    private var isSounding = false
    private var quietTicks = 0
    /// 实际给变速单元的快慢：画面的速度，追进度时偏一点（push），偏到 steerUntil 为止
    private var tempo: Float = 1
    private var push: Float = 0
    private var steerUntil = 0.0
    /// 耳朵听到的位置比画面快了多少秒
    private var error = 0.0
    /// 出口里从第几帧起，放的是源声音的哪一帧、当时多快
    private var marks: [(start: Int, source: Double, tempo: Float)] = []
    /// 变速单元已取走的位置比正在输出的位置超前多少帧。刚清空时是 3840；变过速以后会变，回到 1.0 倍才能逐点比对出来
    private var ahead = 3840.0
    /// ahead 是量准了的。没量准时听到的位置可能差几十毫秒
    private var isCalibrated = true
    /// 上一次看时钟：它走到哪、是什么时刻、当时多快
    private var seen = (time: 0.0, at: 0.0, rate: Float(1))
    #if DEBUG
    private var ticks = 0
    #endif

    /// 读出这条的音轨，把从 start 秒起的声音先备好。读不了返回 nil，声音仍由播放器自己出
    static func load(_ source: Source, at start: Double) async -> SoundTrack? {
        let asset = AVURLAsset(url: source.url, options: source.mime.map { [AVURLAssetOverrideMIMETypeKey: $0] })
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let map = MP4AudioMap(source),
              let stretcher = Stretcher(), let own = try? CMTimebase(sourceClock: .hostTimeClock) else { return nil }
        let sound = SoundTrack(source, asset, track, map, stretcher, own)
        // 还没交出去，只有这里在用，就地备：队列上有正在出声的那一条，不能挡着它
        sound.rewind(to: start)
        // 数据还没下到不算读不了；到了却解不出来才算
        _ = sound.decode(upTo: start + 0.5)
        return sound.retryAt == 0 ? sound : nil
    }

    private init(_ source: Source, _ asset: AVURLAsset, _ track: AVAssetTrack, _ map: MP4AudioMap, _ stretcher: Stretcher, _ own: CMTimebase) {
        self.source = source
        self.asset = asset
        self.track = track
        self.map = map
        self.stretcher = stretcher
        self.own = own
    }

    deinit { timer?.cancel() }

    /// 开始出声，跟着这个时钟
    func follow(_ timebase: CMTimebase) {
        Self.queue.async { [self] in take(timebase) }
    }

    /// 自己走时间。at 是从哪一秒起（在 host 这个时刻），空着就从现在的地方接着；rate 是 0 就停住
    func lead(at time: Double?, host: Double = CACurrentMediaTime(), rate: Float) {
        Self.queue.async { [self] in
            wanted = rate
            let now = CACurrentMediaTime(), start = time.map { $0 + (now - host) * Double(rate) } ?? CMTimebaseGetTime(own).seconds
            // 正出着声、又接得上，就不停；否则先停着，等声音备好了再走
            let flows = isSounding && rate > 0 && timebase.map { abs(CMTimebaseGetTime($0).seconds - start) < 0.15 } == true
            CMTimebaseSetRate(own, rate: 0)
            CMTimebaseSetTime(own, time: CMTime(seconds: start, preferredTimescale: 90000))
            if flows { CMTimebaseSetRate(own, rate: Double(rate)) }
            take(own)
        }
    }

    /// 自己走到了第几秒
    var time: Double { CMTimebaseGetTime(own).seconds }

    /// 回桌面听的时候，换条、等数据都不关出口：一关，系统就把整个 App 停了
    static func stayOpen(_ on: Bool) { queue.async { staysOpen = on } }
    nonisolated(unsafe) private static var staysOpen = false

    private func take(_ timebase: CMTimebase) {
        guard self.timebase !== timebase else { return }
        // 已经在出声，只是换个钟
        if self.timebase != nil { self.timebase = timebase; return }
        Self.current?.halt()
        Self.current = self
        self.timebase = timebase
        let t = DispatchSource.makeTimerSource(queue: Self.queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        Self.queue.async { [self] in
            guard timebase != nil else { return }
            halt()
            Self.current = nil
            // 一会儿没有别的要出声，就把出口关掉
            Self.queue.asyncAfter(deadline: .now() + 3) { if Self.current == nil, !Self.staysOpen { Self.out.stop() } }
        }
    }

    private func halt() {
        timer?.cancel()
        timer = nil
        timebase = nil
        hush()
    }

    private func hush() {
        guard isSounding else { return }
        isSounding = false
        Self.out.fade(to: 0, over: 0.012)
    }

    private func tick() {
        guard let timebase else { return }
        let out = Self.out, leads = timebase === own
        if leads, wanted > 0, CMTimebaseGetRate(own) == 0 {
            // 在等：出口能开、声音也备好了才走
            hush()
            guard out.start(), prime(CMTimebaseGetTime(own).seconds) else { return }
            CMTimebaseSetRate(own, rate: Double(wanted))
        }
        let rate = Float(CMTimebaseGetRate(timebase))
        // 画面停着（暂停、缓冲、放完）：不出声，停久了把出口也关掉
        guard rate > 0 else {
            hush()
            quietTicks += 1
            if quietTicks == 300 { out.stop() }
            return
        }
        quietTicks = 0
        // 出口被系统停了（换了耳机、来电）：重新起
        if isSounding, !out.isRunning { isSounding = false }
        if !isSounding {
            guard begin(timebase, rate) else { return }
        }
        guard fill() else {
            // 后面的声音还没下到：趁手上还剩一点先淡掉，到了再起
            if out.fill < 600 {
                hush()
                // 自己走的时候，后面没到就停下来等。只剩个尾巴就让它走完
                if leads, CMTimebaseGetTime(own).seconds < map.duration - 1 { CMTimebaseSetRate(own, rate: 0) }
            }
            return
        }
        let now = CACurrentMediaTime(), time = CMTimebaseGetTime(timebase).seconds
        // 画面跳了（拖进度、重播）：走过的路和按速度该走的对不上。从新位置重来
        let moved = time - seen.time, should = (now - seen.at) * Double(min(rate, seen.rate))...(now - seen.at) * Double(max(rate, seen.rate))
        // 速度变了，正在追的那一段不作数了
        if rate != seen.rate { steerUntil = 0 }
        seen = (time, now, rate)
        if moved < should.lowerBound - 0.05 || moved > should.upperBound + 0.05 { return hush() }
        guard let heard = heard(at: now) else { return }
        error = heard - time
        // 差得离谱（很久没轮到跑）也重来
        guard abs(error) < 0.5 else { return hush() }
        steer(rate, now)
        #if DEBUG
        ticks += 1
        if ticks % 100 == 0 { Self.log?(String(format: "%.2fs 差 %+.1fms 快慢 %.3f %@", time, error * 1000, tempo, isCalibrated ? "量准" : "估的")) }
        #endif
    }

    /// 追进度：只动快慢，不跳。
    /// 1.0 倍、位置量准了才追：差多少就按 6% 的快慢补多久，补完回到原速再量，不会来回晃。
    /// 平时差不到几毫秒，用不着追，声音就是原样的；要追的是松手以后，出口和变速单元里压过旧速度的声音，会慢几十毫秒。
    /// 变着速的时候位置是估的，而且按下时慢的那一截松手时大半会抵回来，所以只管差得离谱的
    private func steer(_ rate: Float, _ now: Double) {
        if now >= steerUntil {
            push = 0
            let slack = rate != 1 ? 0.4 : isCalibrated ? 0.008 : .infinity
            if abs(error) > slack {
                push = error > 0 ? -0.06 : 0.06
                steerUntil = now + abs(error) / (0.06 * Double(rate))
            }
        }
        tempo = rate * (1 + push)
    }

    /// 从画面现在的位置起出声。先算出现在写进出口的第一帧多久以后进耳朵，就从画面那时会走到的地方起，不用边放边对
    private func begin(_ timebase: CMTimebase, _ rate: Float) -> Bool {
        let out = Self.out
        // 上一段的尾巴淡完了才能清
        guard out.start(), out.isSilent else { return false }
        var time = CMTimebaseGetTime(timebase).seconds
        guard prime(time) else { return false }
        out.flush()
        // 解码花了时间，重新看一眼
        time = CMTimebaseGetTime(timebase).seconds
        let now = CACurrentMediaTime()
        guard let wait = out.delay(at: now), time + Double(rate) * wait >= 0 else { return false }
        stretcher.skip(to: Int(((time + Double(rate) * wait) * Self.sampleRate).rounded()))
        seen = (time, now, rate)
        tempo = rate
        steerUntil = 0
        isSounding = true
        out.fade(to: 1, over: 0.02)
        #if DEBUG
        Self.log?(String(format: "从 %.2fs 起出声，%.0fms 后进耳朵", time, wait * 1000))
        #endif
        return true
    }

    /// 从这一秒起的声音备好了没有。false 是数据还没下到
    private func prime(_ time: Double) -> Bool {
        let primed = Double(stretcher.start) / Self.sampleRate
        if !stretcher.isFresh || primed > time || primed < time - 0.5 { rewind(to: time) }
        return decode(upTo: time + 1)
    }

    /// 从这一秒的声音重新开始备
    private func rewind(to time: Double) {
        reader?.cancelReading()
        reader = nil
        output = nil
        stretcher.reset(at: Int((max(time, 0) * Self.sampleRate).rounded()))
        marks = []
        ahead = 3840
        isCalibrated = true
    }

    /// 把变速后的声音备进出口。false 是数据还没到
    private func fill() -> Bool {
        let out = Self.out
        var rounds = 0
        while out.fill < Self.reserve, rounds < 24 {
            // 变速单元会往前多取一截
            guard decode(upTo: Double(stretcher.pulled + 12000 + Int(Float(Self.block) * tempo)) / Self.sampleRate) else { return false }
            let before = stretcher.pulled
            guard let (l, r) = stretcher.render(tempo: tempo) else { return false }
            let after = stretcher.pulled
            if tempo != 1 { isCalibrated = false } else if let at = stretcher.find(l, near: before - Int(ahead)) {
                ahead = Double(after - at - Self.block)
                isCalibrated = true
            }
            // 别的速度下变速单元内部还多压着一截，量出来大约每快一倍多 3200 帧
            let lead = ahead + 3200 * Double(max(tempo - 1, 0))
            marks.append((out.written, Double(after) - lead - Double(Self.block) * Double(tempo), tempo))
            if marks.count > 400 { marks.removeFirst(200) }
            out.write(l, r, Self.block)
            rounds += 1
        }
        stretcher.trim()
        return true
    }

    /// 现在耳朵听到的是第几秒的声音
    private func heard(at now: Double) -> Double? {
        guard let p = Self.out.position(at: now), let m = marks.last(where: { Double($0.start) <= p }) ?? marks.first else { return nil }
        return (m.source + (p - Double(m.start)) * Double(m.tempo)) / Self.sampleRate
    }

    /// 解到这一秒为止。false 是后面的数据还没下到，或者已经到头了
    private func decode(upTo time: Double) -> Bool {
        let goal = Int(min(time, map.duration - 0.05) * Self.sampleRate)
        while stretcher.end < goal {
            if reader == nil, !open(at: Double(stretcher.end) / Self.sampleRate) { return false }
            guard let buffer = output?.copyNextSampleBuffer() else {
                // 这一段读完了，接着开下一段。读坏了，或者这一段什么都没给，就歇半秒，免得原地转
                let stuck = reader?.status == .failed || !readSome
                reader = nil
                if stuck { retryAt = CACurrentMediaTime() + 0.5; return false }
                continue
            }
            readSome = true
            let at = Int((buffer.presentationTimeStamp.seconds * Self.sampleRate).rounded())
            try? buffer.withAudioBufferList { list, _ in
                guard let b = list.first, let p = b.mData?.assumingMemoryBound(to: Float.self) else { return }
                stretcher.append(p, frames: Int(b.mDataByteSize) / 8, at: at)
            }
        }
        return true
    }

    /// 只开数据已经到齐的一段。边下边播的文件后面是空的，读到空的地方解出来是坏声音
    private func open(at time: Double) -> Bool {
        guard CACurrentMediaTime() >= retryAt, time < map.duration - 0.05 else { return false }
        let span = [30.0, 12, 6, 3, 1.5, 0.8].first { s in
            map.bytes(from: time - 0.3, to: min(time + s, map.duration)).map { source.has?($0) ?? true } ?? false
        }
        guard let span, let r = try? AVAssetReader(asset: asset) else { return false }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        o.alwaysCopiesSampleData = false
        guard r.canAdd(o) else { return false }
        r.add(o)
        r.timeRange = CMTimeRange(start: CMTime(seconds: time, preferredTimescale: 44100), duration: CMTime(seconds: span, preferredTimescale: 44100))
        guard r.startReading() else { retryAt = CACurrentMediaTime() + 0.5; return false }
        reader = r
        output = o
        readSome = false
        return true
    }
}

private extension MP4AudioMap {
    init?(_ source: SoundTrack.Source) {
        guard let handle = try? FileHandle(forReadingFrom: source.url) else { return nil }
        defer { try? handle.close() }
        self.init { offset, count in
            guard source.has?(offset..<(offset + Int64(count))) ?? true else { return nil }
            try? handle.seek(toOffset: UInt64(offset))
            return try? handle.read(upToCount: count)
        }
    }
}

// MARK: - 变速

/// 自己驱动的一条小管线：源声音 → 系统的变速单元 → 取出结果。
/// 在自己的线程上一块一块地算，每块取走了多少源、出来的是哪一段都看得见；1.0 倍时它逐点透明
private final class Stretcher {
    private let engine = AVAudioEngine()
    private let pitch = AVAudioUnitTimePitch()
    private let buffer: AVAudioPCMBuffer
    private var left: [Float] = [], right: [Float] = []
    /// left[0] 是第几帧
    private var base = 0
    /// 变速单元取到了第几帧
    private(set) var pulled = 0
    /// 这一轮从第几帧起的；还一块都没算过
    private(set) var start = 0
    private(set) var isFresh = true
    var end: Int { base + left.count }

    init?() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: SoundTrack.sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256) else { return nil }
        self.buffer = buffer
        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, count, list -> OSStatus in
            let n = Int(count), from = pulled - base, have = max(min(left.count - from, n), 0)
            let out = UnsafeMutableAudioBufferListPointer(list)
            for (i, channel) in [left, right].enumerated() where i < out.count {
                guard let p = out[i].mData?.assumingMemoryBound(to: Float.self) else { continue }
                channel.withUnsafeBufferPointer { src in
                    if have > 0 { p.update(from: src.baseAddress! + from, count: have) }
                    if have < n { (p + have).update(repeating: 0, count: n - have) }
                }
            }
            pulled += n
            return noErr
        }
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 256)
            try engine.start()
        } catch { return nil }
    }

    deinit { engine.stop() }

    /// 清空重来：下一块输出从这一帧起
    func reset(at frame: Int) {
        pitch.reset()
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
        base = frame
        pulled = frame
        start = frame
        isFresh = true
    }

    /// 还一块都没算的时候，把起点往后挪到这一帧
    func skip(to frame: Int) {
        guard isFresh, frame > base else { return }
        let drop = min(frame - base, left.count)
        left.removeFirst(drop)
        right.removeFirst(drop)
        base += drop
        pulled = base
        start = base
    }

    /// 交错的双声道。at 是这段第一帧的帧号，和已有的接不上就补齐或丢掉重叠的
    func append(_ p: UnsafePointer<Float>, frames: Int, at: Int) {
        var skip = 0
        if at > end, at - end < 4410 { left.append(contentsOf: repeatElement(0, count: at - end)); right.append(contentsOf: repeatElement(0, count: at - end)) }
        else if at < end { skip = min(end - at, frames) }
        guard frames > skip else { return }
        left.reserveCapacity(left.count + frames - skip)
        right.reserveCapacity(right.count + frames - skip)
        for i in skip..<frames { left.append(p[i * 2]); right.append(p[i * 2 + 1]) }
    }

    func render(tempo: Float) -> (UnsafePointer<Float>, UnsafePointer<Float>)? {
        if pitch.rate != tempo { pitch.rate = tempo }
        isFresh = false
        guard (try? engine.renderOffline(256, to: buffer)) == .success, buffer.frameLength == 256, let data = buffer.floatChannelData else { return nil }
        return (UnsafePointer(data[0]), UnsafePointer(data[1]))
    }

    /// 1.0 倍时输出和源逐点相同：在估的位置前后找这一块对应源的哪一帧。
    /// 太安静的不比；重复的声音（长音、电子乐）好几处都对得上，也不算数
    func find(_ block: UnsafePointer<Float>, near guess: Int) -> Int? {
        var loud: Float = 0
        for i in stride(from: 0, to: 256, by: 8) { loud += abs(block[i]) }
        guard loud > 0.2 else { return nil }
        func same(_ at: Int) -> Bool {
            let o = at - base
            guard o >= 0, o + 256 <= left.count else { return false }
            for i in stride(from: 0, to: 256, by: 5) where abs(left[o + i] - block[i]) > 1e-4 { return false }
            return true
        }
        var found: Int?
        for at in (guess - 4000)...(guess + 4000) where same(at) {
            guard found == nil else { return nil }
            found = at
        }
        return found
    }

    /// 已经用过的只留半秒，比对位置要用
    func trim() {
        let drop = pulled - 22050 - base
        guard drop > 44100 else { return }
        left.removeFirst(drop)
        right.removeFirst(drop)
        base += drop
    }
}

// MARK: - 出声

/// 真正出声的那一头：实时线程里只做拷贝和淡入淡出
private final class Output: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let capacity = 16384
    private let left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let state: UnsafeMutablePointer<State>
    private var latency = 0.0
    /// 起不来（来电话的时候）歇一会儿再试
    private var retryAt = 0.0

    private struct State {
        var written = 0, played = 0
        var gain: Float = 0, target: Float = 0, step: Float = 0
        /// 上一轮：系统来取的时刻、取了多少帧、取之前放到第几帧
        var host: UInt64 = 0, count = 0, before = 0
    }

    init() {
        left = .allocate(capacity: capacity)
        right = .allocate(capacity: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        state = .allocate(capacity: 1)
        state.initialize(to: State())
        let format = AVAudioFormat(standardFormatWithSampleRate: SoundTrack.sampleRate, channels: 2)!
        let (left, right, lock, state, capacity) = (left, right, lock, state, capacity)
        let node = AVAudioSourceNode(format: format) { silent, stamp, count, list -> OSStatus in
            let n = Int(count), out = UnsafeMutableAudioBufferListPointer(list)
            guard out.count >= 2, let a = out[0].mData?.assumingMemoryBound(to: Float.self), let b = out[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            os_unfair_lock_lock(lock)
            var s = state.pointee
            s.host = stamp.pointee.mFlags.contains(.hostTimeValid) && stamp.pointee.mHostTime != 0 ? stamp.pointee.mHostTime : mach_absolute_time()
            s.count = n
            s.before = s.played
            let take = min(n, s.written - s.played)
            if take > 0 {
                let at = s.played % capacity, first = min(take, capacity - at)
                a.update(from: left + at, count: first)
                b.update(from: right + at, count: first)
                if first < take {
                    (a + first).update(from: left, count: take - first)
                    (b + first).update(from: right, count: take - first)
                }
                s.played += take
            }
            if take < n { (a + take).update(repeating: 0, count: n - take); (b + take).update(repeating: 0, count: n - take) }
            if s.gain == s.target {
                if s.gain == 0 { a.update(repeating: 0, count: n); b.update(repeating: 0, count: n); silent.pointee = true }
            } else {
                for i in 0..<n {
                    if s.gain != s.target { s.gain = s.step > 0 ? min(s.gain + s.step, s.target) : max(s.gain + s.step, s.target) }
                    a[i] *= s.gain
                    b[i] *= s.gain
                }
            }
            state.pointee = s
            os_unfair_lock_unlock(lock)
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    private func locked<T>(_ body: (inout State) -> T) -> T {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return body(&state.pointee)
    }

    var isRunning: Bool { engine.isRunning }

    func start() -> Bool {
        if engine.isRunning { return true }
        guard CACurrentMediaTime() >= retryAt else { return false }
        AudioSession.activate()
        engine.prepare()
        guard (try? engine.start()) != nil else { retryAt = CACurrentMediaTime() + 0.5; return false }
        latency = engine.outputNode.presentationLatency
        locked { $0 = State(written: $0.written, played: $0.written) }
        return true
    }

    func stop() {
        guard engine.isRunning else { return }
        engine.stop()
    }

    var isSilent: Bool { locked { $0.gain == 0 && $0.target == 0 } }
    var fill: Int { locked { $0.written - $0.played } }
    var written: Int { locked { $0.written } }

    /// 丢掉还没放的。下一轮系统来取时，取到的就是之后写进来的第一帧
    func flush() { locked { $0.played = $0.written; $0.before = $0.written - $0.count } }

    func write(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) {
        let at = locked { $0.written % capacity }, first = min(n, capacity - at)
        (left + at).update(from: l, count: first)
        (right + at).update(from: r, count: first)
        if first < n { left.update(from: l + first, count: n - first); right.update(from: r + first, count: n - first) }
        locked { $0.written += n }
    }

    func fade(to target: Float, over seconds: Double) {
        locked {
            $0.target = target
            $0.step = (target - $0.gain) / Float(max(seconds, 0.001) * SoundTrack.sampleRate)
            if $0.step == 0 { $0.gain = target }
        }
    }

    private static let tick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    /// 这一刻喇叭里放到了第几帧（带小数）。出口刚开、系统还没来取过时不知道
    func position(at now: Double) -> Double? {
        let (host, before) = locked { ($0.host, $0.before) }
        guard host != 0 else { return nil }
        return Double(before) + (now - Double(host) * Self.tick - latency) * SoundTrack.sampleRate
    }

    /// 现在写进来的第一帧，多少秒以后进耳朵
    func delay(at now: Double) -> Double? {
        position(at: now).map { max(Double(written) - $0, 0) / SoundTrack.sampleRate }
    }
}
