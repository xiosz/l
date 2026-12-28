// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation

/// 抖音自带的表情：正文里写成 [捂脸] 这样的代码，这里查它对应的图片。
/// 用的是抖音 App 自己下载的那个表情包，图片都存在本地
@MainActor
@Observable
public final class Emoticons {
    public struct Item: Identifiable, Sendable {
        public let code: String
        public let url: URL
        public var id: String { code }
    }

    public static let shared = Emoticons()
    /// 按抖音自己的顺序，给表情面板用
    public private(set) var items: [Item] = []
    public private(set) var urls: [String: URL] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?
    private static let checked = "emoticons.checked"

    private init() { if let p = EmoticonPack.saved { fill(p) } }

    private func fill(_ p: EmoticonPack) {
        let all = p.entries.map { (listed: $0.isListed, item: Item(code: $0.code, url: p.folder.appending(path: $0.file))) }
        items = all.filter(\.listed).map(\.item)
        urls = Dictionary(all.map { ($0.item.code, $0.item.url) }, uniquingKeysWith: { a, _ in a })
    }

    /// 第一次碰到表情时下载，之后每周看一次抖音有没有出新的
    public func loadIfNeeded() {
        let now = Date.now.timeIntervalSince1970
        guard loading == nil, urls.isEmpty || now - UserDefaults.standard.double(forKey: Self.checked) > 7 * 86_400 else { return }
        loading = Task {
            defer { loading = nil }
            guard let latest = await EmoticonPack.latest() else { return }
            UserDefaults.standard.set(now, forKey: Self.checked)
            fill(latest)
            DYLiveModel.log("DDEMOTICON n=\(urls.count) listed=\(items.count)")
        }
    }

    /// 等到有表可查；已经有表就不等更新
    func ready() async {
        loadIfNeeded()
        if urls.isEmpty { await loading?.value }
    }
}
