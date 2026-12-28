// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import AweCore
import UIKit

/// 图集：横着一张一张翻。每张图和视频用同一套铺满规则，只留现在这张和前后两张在内存里。
final class GalleryView: UIView, UIScrollViewDelegate, GallerySurface {
    private let scroll = UIScrollView()
    private var pages: [GalleryPage] = []
    private(set) var page = 0
    /// 是不是当前条。不是的时候只备第一张
    private var isCurrent = false
    private var isPlaying = false
    /// 按图片比例算它放在哪
    var place: ((CGFloat) -> CGRect)? { didSet { setNeedsLayout() } }
    /// 手指开始翻，或者翻到了另一张
    var onTurn: ((Int?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.scrollsToTop = false
        scroll.delegate = self
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ post: Post?) {
        pages.forEach { $0.close(); $0.removeFromSuperview() }
        pages = post.map { p in zip(p.images, p.clips).map { GalleryPage(image: $0, clip: $1) } } ?? []
        for p in pages {
            p.onLoad = { [weak self] in self?.setNeedsLayout() }
            scroll.addSubview(p)
        }
        page = 0
        isCurrent = false
        isPlaying = false
        scroll.contentOffset = .zero
        refresh()
        setNeedsLayout()
    }

    // MARK: 自动翻

    var isPageReady: Bool { pages.indices.contains(page) && pages[page].isLoaded && !scroll.isTracking && !scroll.isDecelerating }
    var dwell: Double { pages.indices.contains(page) ? max(3, pages[page].clipLength) : 3 }

    func turn(to i: Int, animated: Bool) {
        guard pages.indices.contains(i), i != page else { return }
        page = i
        refresh()
        layoutIfNeeded()
        let to = CGPoint(x: CGFloat(i) * bounds.width, y: 0)
        if animated, window != nil {
            UIView.animate(springDuration: 0.5, bounce: 0, options: [.allowUserInteraction]) { self.scroll.contentOffset = to }
        } else { scroll.contentOffset = to }
    }

    func play(_ on: Bool) {
        isPlaying = on
        if on { isCurrent = true }
        refresh()
    }

    /// 翻走了：停下短片，图留着，划回来还在原来那张
    private func refresh() {
        for (i, p) in pages.enumerated() {
            let gap = i - page
            if gap == 0 || (isCurrent && (-1...2).contains(gap)) { p.load() } else if abs(gap) > 2 { p.unload() }
            p.setClip(playing: isPlaying && gap == 0)
        }
    }

    // MARK: 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let resized = scroll.frame.size != bounds.size
        scroll.frame = bounds
        for (i, p) in pages.enumerated() {
            p.frame = CGRect(x: CGFloat(i) * bounds.width, y: 0, width: bounds.width, height: bounds.height)
            p.fit(place?(p.aspect) ?? p.bounds)
        }
        scroll.contentSize = CGSize(width: bounds.width * CGFloat(pages.count), height: bounds.height)
        if resized { scroll.contentOffset.x = CGFloat(page) * bounds.width }
    }

    func scrollViewWillBeginDragging(_ s: UIScrollView) { onTurn?(nil) }

    func scrollViewDidScroll(_ s: UIScrollView) {
        guard s.isTracking || s.isDecelerating, bounds.width > 0, !pages.isEmpty else { return }
        let i = min(max(Int((s.contentOffset.x / bounds.width).rounded()), 0), pages.count - 1)
        guard i != page else { return }
        page = i
        refresh()
        onTurn?(i)
    }
}

/// 一张图，实况照片上面再盖一段静音循环的短片，出画面了才淡进来
private final class GalleryPage: UIView {
    private let url: URL
    private let clip: URL?
    private let picture = UIImageView()
    private var film: ClipView?
    private var wanted = false
    private(set) var isLoaded = false
    var aspect: CGFloat = 0.75
    var onLoad: (() -> Void)?
    var clipLength: Double { film?.length ?? 0 }

    init(image: URL, clip: URL?) {
        url = image
        self.clip = clip
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        addSubview(picture)
    }

    required init?(coder: NSCoder) { fatalError() }

    func load() {
        guard !wanted else { return }
        wanted = true
        if let hit = ImageStore.shared.cached(url, pixels: 1600) { set(hit); return }
        Task { [weak self, url] in
            let img = await ImageStore.shared.image(url, pixels: 1600)
            guard let self, self.wanted else { return }
            // 没拿到的下次翻到再试
            guard let img else { self.wanted = false; return }
            self.set(img)
            self.picture.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.picture.alpha = 1 }
        }
    }

    func unload() {
        wanted = false
        isLoaded = false
        picture.image = nil
    }

    private func set(_ img: UIImage) {
        picture.image = img
        isLoaded = true
        if img.size.height > 0 { aspect = img.size.width / img.size.height }
        onLoad?()
    }

    func fit(_ r: CGRect) {
        picture.frame = r
        film?.frame = r
    }

    func setClip(playing: Bool) {
        guard let clip else { return }
        if playing {
            if film == nil {
                let f = ClipView(clip)
                f.frame = picture.frame
                addSubview(f)
                film = f
            }
            film?.player.play()
        } else if let f = film {
            f.player.pause()
            // 还停在这一张（暂停、切到后台）就留着画面，翻走才拆
            if superview.map({ ($0 as? UIScrollView)?.contentOffset.x ?? 0 }) != frame.minX { close() }
        }
    }

    func close() {
        film?.close()
        film?.removeFromSuperview()
        film = nil
    }
}

private final class ClipView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var ready: NSKeyValueObservation?
    private(set) var length: Double = 0

    init(_ url: URL) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        alpha = 0
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        let item = AVPlayerItem(asset: AweClient.mediaAsset(url))
        looper = AVPlayerLooper(player: player, templateItem: item)
        let l = layer as! AVPlayerLayer
        l.player = player
        l.videoGravity = .resizeAspectFill
        ready = l.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, l.isReadyForDisplay, self.alpha == 0 else { return }
                self.length = self.player.currentItem?.duration.seconds ?? 0
                if !self.length.isFinite { self.length = 0 }
                UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.alpha = 1 }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func close() {
        ready = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}
