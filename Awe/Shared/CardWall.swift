// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 卡片瀑布流，和抖音自己的双列一样：封面、标题、作者和赞数。外屏两列，展开横着四列。
/// 每张卡片多高事先就能算准，直接摆到位，只画屏幕附近的。几个 LazyVStack 并排会估错高度，中间空出一块
struct CardWall: View {
    let posts: [Post]
    let shelf: Shelf
    let zoom: Namespace.ID
    let open: (Int) -> Void
    let loadMore: () async -> Void
    @State private var width: CGFloat = 0
    /// 滚到第几格了，一格 300 点。按格更新，不用每一帧都重算
    @State private var step = 0
    private static let grid: CGFloat = 300

    var body: some View {
        let _ = shelf.arrange(posts, width: width)
        let top = CGFloat(step) * Self.grid
        Board(height: shelf.height) {
            ForEach(shelf.places.filter { $0.frame.maxY > top - 600 && $0.frame.minY < top + 1700 }) { p in
                PostCard(post: p.post, zoom: zoom) { open(p.index) }
                    .layoutValue(key: Spot.self, value: p.frame)
                    // 要来的不够多，数目一变会再要
                    .task(id: posts.count) { if p.index >= posts.count - 6 { Task { await loadMore() } } }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: Int.self) { Int((max(-$0.frame(in: .scrollView(axis: .vertical)).minY, 0) / Self.grid).rounded(.down)) } action: { step = $0 }
        .padding(.horizontal, Shelf.gap)
    }
}

/// 每张卡片摆在哪。只往后接着排，前面排好的不重算
@MainActor
final class Shelf {
    struct Place: Identifiable {
        let index: Int, post: Post, frame: CGRect
        var id: String { post.id }
    }
    static let gap: CGFloat = 4
    private(set) var places: [Place] = []
    private var bottoms: [CGFloat] = []
    private var width: CGFloat = 0
    private var font: CGFloat = 0
    var height: CGFloat { bottoms.max() ?? 0 }

    /// 宽度没变，只是后面又来了几张
    func arrange(_ posts: [Post]) { arrange(posts, width: width) }

    func arrange(_ posts: [Post], width: CGFloat) {
        guard width > 0 else { return }
        let columns = max(Int(width / 200), 2), font = PostCard.titleFont.pointSize
        let goesOn = self.width == width && self.font == font && places.count <= posts.count
            && (places.isEmpty || posts[0].id == places[0].id && posts[places.count - 1].id == places[places.count - 1].id)
        if !goesOn {
            places = []
            bottoms = Array(repeating: 0, count: columns)
            self.width = width
            self.font = font
        }
        let w = (width - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
        // 哪列矮就放哪列
        for i in places.count..<posts.count {
            let c = bottoms.indices.min { bottoms[$0] < bottoms[$1] - 0.5 } ?? 0, h = PostCard.height(posts[i], width: w)
            places.append(Place(index: i, post: posts[i], frame: CGRect(x: CGFloat(c) * (w + Self.gap), y: bottoms[c], width: w, height: h)))
            bottoms[c] += h + Self.gap
        }
    }
}

private struct Spot: LayoutValueKey { static let defaultValue = CGRect.zero }

/// 按算好的位置摆。不能用 offset：系统按偏移前的位置判断在不在屏幕里，会漏画
private struct Board: Layout {
    let height: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { CGSize(width: proposal.width ?? 0, height: height) }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews {
            let f = v[Spot.self]
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }
}

private struct PostCard: View {
    let post: Post
    let zoom: Namespace.ID
    let open: () -> Void

    /// 竖的最多 3:4，横的不裁成竖的
    private static func aspect(_ p: Post) -> Double { min(max(p.aspect, 0.75), 1.35) }
    static var titleFont: UIFont { .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium) }

    /// 和下面的排法一一对应
    static func height(_ p: Post, width: CGFloat) -> CGFloat {
        var lines = 0
        if !p.words.isEmpty {
            let one = (p.words as NSString).size(withAttributes: [.font: titleFont]).width
            lines = one > width - CardFoot.inset * 2 || p.words.contains("\n") ? 2 : 1
        }
        return (width / aspect(p)).rounded() + CardFoot.height(lines: lines)
    }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 0) {
                RemoteImage(url: post.poster, pixels: 640)
                    .overlay(alignment: .topTrailing) {
                        if !post.isGallery {
                            Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(.black.opacity(0.35), in: .circle).padding(8)
                        }
                    }
                    .matchedTransitionSource(id: post.id, in: zoom) { $0.clipShape(.rect(cornerRadius: CardFoot.radius)) }
                CardFoot(title: post.words, author: post.author, symbol: "heart", count: post.likes.short)
            }
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

/// 卡片下半截：标题、头像昵称、右边一个数
struct CardFoot: View {
    let title: String
    let author: Author
    let symbol: String
    let count: String
    var lines = 2
    static let inset: CGFloat = 8, radius: CGFloat = 6, spacing: CGFloat = 7
    private static var byline: CGFloat { max(ceil(UIFont.preferredFont(forTextStyle: .caption1).lineHeight), 18) }

    static func height(lines: Int) -> CGFloat {
        inset * 2 + 2 + byline + (lines > 0 ? ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) * CGFloat(lines) + spacing : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if !title.isEmpty {
                RichText(title, size: 17).font(.subheadline.weight(.medium)).lineLimit(lines).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 5) {
                Avatar(url: author.avatar, size: 18)
                Text(author.name).lineLimit(1)
                Spacer(minLength: 4)
                if !count.isEmpty {
                    Image(systemName: symbol).imageScale(.medium)
                    Text(count).monospacedDigit().lineLimit(1).fixedSize()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .frame(height: Self.byline)
        }
        .padding(.horizontal, Self.inset).padding(.top, Self.inset).padding(.bottom, Self.inset + 2)
    }
}

extension View {
    /// 墙上一张卡片的底
    func card() -> some View {
        background(.primary.opacity(0.035)).clipShape(.rect(cornerRadius: CardFoot.radius)).contentShape(.rect(cornerRadius: CardFoot.radius))
    }
}
