// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 听抖音：上面是画面，底下是播放器那一套。宽屏上歌单停在右边，窄屏点开
struct ListenScreen: View {
    let listener: Listener
    var isFront = true
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsQueue = false

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets, fold = geo.fold
            let isBook = fold?.isTabletop == false, isWide = fold == nil && geo.size.width >= 800
            ZStack {
                if let post = listener.current {
                    if let fold, fold.isTabletop {
                        // 立在桌上：画面在上半屏，按的都在下半屏
                        VStack(spacing: 0) {
                            ListenPicture(listener: listener, post: post).padding(.bottom, 16)
                                .frame(height: max(fold.first.maxY - safe.top, 0))
                            deck(post, hasQueue: true).padding(.top, fold.second.minY - fold.first.maxY + 20).frame(maxHeight: .infinity)
                        }
                    } else if isBook || isWide {
                        let left = fold.map { $0.first.width - safe.leading } ?? geo.size.width * 0.56
                        HStack(spacing: 0) {
                            player(post, hasQueue: false).frame(width: left)
                            ListenQueue(listener: listener).padding(.leading, fold.map { $0.second.minX - $0.first.maxX } ?? 0)
                        }
                    } else {
                        player(post, hasQueue: true)
                    }
                } else {
                    FeedPlaceholder(model: listener.model)
                    if listener.model.phase == .ready { ProgressView().controlSize(.large) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { Ambient(url: listener.current?.cover).ignoresSafeArea() }
        .immersive()
        .navigationTitle(listener.source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            Picker("听什么", selection: Binding(get: { listener.source }, set: { listener.pick($0) })) {
                ForEach(listener.sources, id: \.self) { Text($0.name).tag($0) }
            }
        }
        .sheet(isPresented: $showsQueue) {
            ListenQueue(listener: listener)
                .presentationDetents([.fraction(0.62), .fraction(0.98)]).presentationDragIndicator(.visible)
                .preferredColorScheme(.dark).quietSheet(dim: 0.28)
        }
        .onChange(of: isFront, initial: true) { _, front in listener.setFront(front) }
        .onChange(of: scenePhase) { _, now in
            if now == .background { listener.pool.setAway(true) } else if now == .active { listener.pool.setAway(false) }
        }
        .onDisappear { if !router.path.contains(.listen(listener)) { listener.close() } }
    }

    private func player(_ post: Post, hasQueue: Bool) -> some View {
        VStack(spacing: 0) {
            ListenPicture(listener: listener, post: post).frame(maxHeight: .infinity).padding(.vertical, 14)
            deck(post, hasQueue: hasQueue)
        }
        .padding(.bottom, 6)
    }

    private func deck(_ post: Post, hasQueue: Bool) -> some View {
        VStack(spacing: 0) {
            ListenWords(listener: listener, post: post)
            ListenProgress(listener: listener).padding(.top, 16)
            Transport(listener: listener).padding(.top, 8)
            extras(hasQueue).padding(.top, 10)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .frame(maxWidth: 520)
    }

    private func extras(_ hasQueue: Bool) -> some View {
        let pool = listener.pool
        return HStack(spacing: 0) {
            Menu {
                Picker("倍速", selection: Binding(get: { pool.rate }, set: { pool.rate = $0 })) {
                    ForEach(Set([0.75, 1, 1.25, 1.5, 1.75, 2, 3, pool.rate] as [Float]).sorted(), id: \.self) { Text($0 == 1 ? "正常" : $0.speed).tag($0) }
                }
            } label: { extra(pool.rate != 1) { Text(pool.rate.speed).font(.system(size: 17, weight: .semibold)).monospacedDigit() } }
                .accessibilityLabel("倍速")
            SleepButton(listener: listener) { on, text in
                extra(on) { if let text { Text(text).font(.system(size: 15, weight: .semibold)).monospacedDigit() } else { Image(systemName: "timer") } }
            }
            Button { listener.repeatsOne.toggle() } label: { extra(listener.repeatsOne) { Image(systemName: listener.repeatsOne ? "repeat.1" : "repeat") } }
                .accessibilityLabel("单条循环").accessibilityAddTraits(listener.repeatsOne ? .isSelected : [])
                .sensoryFeedback(.selection, trigger: listener.repeatsOne)
            if hasQueue {
                Button { showsQueue = true } label: { extra(false) { Image(systemName: "list.bullet") } }.accessibilityLabel("播放列表")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 18, weight: .medium))
    }

    private func extra(_ isOn: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        content().contentTransition(.symbolEffect(.replace)).foregroundStyle(.white.opacity(isOn ? 1 : 0.6))
            .frame(maxWidth: .infinity).frame(height: 44).contentShape(.rect)
    }
}

/// 几分钟以后停
private struct SleepButton<Face: View>: View {
    let listener: Listener
    @ViewBuilder let face: (Bool, String?) -> Face
    var body: some View {
        Menu {
            ForEach([15, 30, 60, 90], id: \.self) { m in Button("\(m)分钟") { listener.sleep = .at(.now + Double(m) * 60) } }
            Button("播完这条") { listener.sleep = .afterThis }
            if listener.sleep != nil { Divider(); Button("不定时", systemImage: "xmark") { listener.sleep = nil } }
        } label: { face(listener.sleep != nil, listener.sleep == .afterThis ? "本条" : listener.minutesLeft.map { "\($0)分" }) }
            .accessibilityLabel("定时停止")
    }
}

/// 画面：比例不变，圆角。停着的时候小一点
private struct ListenPicture: View {
    let listener: Listener
    let post: Post
    var body: some View {
        RemoteImage(url: post.cover, pixels: 900)
            .overlay { ListenVideo(pool: listener.pool, id: post.id).id(post.id) }
            .aspectRatio(post.aspect, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .scaleEffect(listener.pool.clock.isPaused ? 0.9 : 1)
            .animation(.spring(duration: 0.4, bounce: 0.25), value: listener.pool.clock.isPaused)
            .onTapGesture { listener.toggle() }
            .padding(.horizontal, 22)
            .accessibilityHidden(true)
    }
}

private struct ListenVideo: UIViewRepresentable {
    let pool: PlayerPool
    let id: String
    func makeUIView(context: Context) -> VideoView { VideoView() }
    func updateUIView(_ v: VideoView, context: Context) {
        // 还没轮到这条时给不了画面，轮到了会再来一次
        _ = pool.clock.duration
        guard pool.currentID == id, v.current == nil else { return }
        pool.attach(v, to: id)
    }
}

private struct ListenWords: View {
    let listener: Listener
    let post: Post
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var showsPanel = false

    var body: some View {
        let r = Reactions.of(post)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                RichText(post.words.isEmpty ? post.caption : post.words, size: 19).font(.headline).lineLimit(2)
                Button { router.open(.author(post.author)) } label: { Text(post.author.name).font(.subheadline).foregroundStyle(.white.opacity(0.65)).lineLimit(1).contentShape(.rect) }
                    .accessibilityLabel("\(post.author.name)的主页")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(post.id).transition(.blurReplace)
            Button { _ = r.pokeLike(post, client: client, router: router) } label: {
                Image(systemName: r.isLiked ? "heart.fill" : "heart").foregroundStyle(r.isLiked ? Color.brand : .white)
                    .contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, options: .speed(1.6), value: r.pokes)
                    .frame(width: 46, height: 48).contentShape(.rect)
            }
            .accessibilityLabel("赞").accessibilityValue(r.likes.short).accessibilityAddTraits(r.isLiked ? .isSelected : [])
            Button { showsPanel = true } label: { Image(systemName: "bubble").frame(width: 46, height: 48).contentShape(.rect) }
                .accessibilityLabel("评论").padding(.trailing, -12)
                .sheet(isPresented: $showsPanel) {
                    PostPanel(post: post, model: listener.model) { showsPanel = false }
                        .id(post.id)
                        .presentationDetents([.fraction(0.62), .fraction(0.98)]).presentationDragIndicator(.visible)
                        .preferredColorScheme(.dark).quietSheet(dim: 0.28)
                }
        }
        .buttonStyle(.plain)
        .font(.system(size: 21, weight: .medium))
        .animation(.smooth(duration: 0.28), value: post.id)
    }
}

/// 进度条：平时细，按住变粗，松手才跳
private struct ListenProgress: View {
    let listener: Listener
    @State private var drag: Double?
    @State private var from = 0.0
    @State private var width: CGFloat = 1

    var body: some View {
        let clock = listener.pool.clock, total = max(clock.duration, 0.1), now = min(drag ?? clock.time, total)
        VStack(spacing: 7) {
            Capsule().fill(.white.opacity(0.22))
                .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(drag == nil ? 0.85 : 1)).frame(width: width * now / total) }
                .clipShape(.capsule)
                .frame(height: drag == nil ? 6 : 11)
                .frame(height: 14)
            HStack {
                Text(now.clock)
                Spacer()
                Text(clock.duration.clock)
            }
            .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.white.opacity(drag == nil ? 0.6 : 1))
        }
        .contentShape(.rect)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { g in
                if drag == nil { from = clock.time }
                drag = min(max(from + g.translation.width / width * total, 0), total)
            }
            .onEnded { _ in if let drag { listener.seek(drag) }; drag = nil })
        .animation(.spring(duration: 0.25), value: drag == nil)
        .sensoryFeedback(.selection, trigger: drag == nil)
        .accessibilityElement().accessibilityLabel("进度").accessibilityValue("\(now.clock)，共\(clock.duration.clock)")
        .accessibilityAdjustableAction { listener.skip($0 == .increment ? 15 : -15) }
    }
}

private struct Transport: View {
    let listener: Listener
    /// 等数据等了一会儿了
    @State private var isStuck = false
    var body: some View {
        let isPaused = listener.pool.clock.isPaused, isWaiting = listener.pool.clock.isWaiting && !isPaused
        HStack(spacing: 0) {
            key("上一条", "backward.fill", 25) { Task { await listener.step(-1) } }
            key("后退15秒", "gobackward.15", 25) { listener.skip(-15) }
            key(isPaused ? "播放" : "暂停", isPaused ? "play.fill" : "pause.fill", 42) { listener.toggle() }
                .opacity(isStuck ? 0 : 1).overlay { if isStuck { ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false) } }
                .task(id: isWaiting) {
                    if isWaiting { try? await Task.sleep(for: .seconds(0.8)) }
                    if !Task.isCancelled { isStuck = isWaiting }
                }
            key("前进15秒", "goforward.15", 25) { listener.skip(15) }
            key("下一条", "forward.fill", 25) { Task { await listener.step(1) } }.disabled(!listener.hasNext)
        }
    }

    private func key(_ name: String, _ symbol: String, _ size: CGFloat, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity).frame(height: 60).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }
}

/// 歌单
struct ListenQueue: View {
    let listener: Listener

    var body: some View {
        let posts = listener.queue, now = listener.current?.id
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(posts) { p in
                        Button { listener.play(p) } label: { row(p, isOn: p.id == now) }.buttonStyle(.plain).id(p.id)
                            .onAppear { if p.id == posts.last?.id { Task { await listener.model.loadMore() } } }
                    }
                    if listener.model.hasMore { ProgressView().padding(20) }
                }
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .onAppear { if let now { reader.scrollTo(now, anchor: .center) } }
            .onChange(of: now) { if let now { withAnimation(.smooth) { reader.scrollTo(now, anchor: .center) } } }
        }
    }

    private func row(_ p: Post, isOn: Bool) -> some View {
        HStack(spacing: 12) {
            RemoteImage(url: p.poster, pixels: 200).frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    if isOn {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.45))
                        Image(systemName: "waveform").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                            .symbolEffect(.variableColor.iterative, options: .repeat(.continuous), isActive: !listener.pool.clock.isPaused)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                RichText(p.words.isEmpty ? p.caption : p.words, size: 17).font(.subheadline.weight(isOn ? .semibold : .regular)).lineLimit(2)
                Text("\(p.author.name) · \(p.duration.clock)").font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
