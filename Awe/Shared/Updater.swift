// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// GitHub 上有没有新版本。
/// 没登录的 API 一小时只给 60 次，按出口 IP 算，同一个运营商出口、同一个代理的人共用，304 也算一次。
/// 所以每次打开只看网页版的 releases/latest 跳到哪个标签，不占这个额度；点了检测更新才用一次 API 拿日志和安装包
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    struct Release: Hashable {
        let version: String
        var notes = ""
        var date: Date?
        let page: URL
        var package: URL?
        var sha256: String?
    }

    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    private static let repo = "huami1314/Awe"
    /// 比现在新的版本号
    private(set) var latest: String?
    private var seen = UserDefaults.standard.string(forKey: "update.seen") { didSet { UserDefaults.standard.set(seen, forKey: "update.seen") } }
    /// 有新版本，还没点进去看过
    var hasNews: Bool { latest != nil && latest != seen }
    func markSeen() { seen = latest }

    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c, delegate: StaysPut(), delegateQueue: nil)
    }()

    /// 打开时悄悄看一眼
    func peek() async {
        guard let (_, r) = try? await session.data(from: URL(string: "https://github.com/\(Self.repo)/releases/latest")!),
              let to = (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)), to.pathComponents.contains("tag") else { return }
        latest = Self.newer(to.lastPathComponent)
    }

    /// 没有更新的就是 nil
    func check() async throws -> Release? {
        var q = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        q.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (d, r) = try await session.data(for: q)
        switch (r as? HTTPURLResponse)?.statusCode {
        case 200: break
        // 还没发过版
        case 404: latest = nil; return nil
        default:
            // 额度用完了：版本号从网页那边拿，日志去网页上看
            await peek()
            guard let latest else { throw CheckError() }
            return Release(version: latest, page: URL(string: "https://github.com/\(Self.repo)/releases/latest")!)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let o = try decoder.decode(Reply.self, from: d)
        latest = Self.newer(o.tagName)
        guard let latest else { return nil }
        let ipa = o.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
        return Release(version: latest, notes: o.body ?? "", date: o.publishedAt, page: o.htmlUrl, package: ipa?.browserDownloadUrl,
                       sha256: ipa?.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil })
    }

    private struct Reply: Decodable {
        struct Asset: Decodable { let name: String, browserDownloadUrl: URL, digest: String? }
        let tagName: String, body: String?, publishedAt: Date?, htmlUrl: URL, assets: [Asset]
    }

    private struct CheckError: LocalizedError { var errorDescription: String? { "检测失败，请稍后重试" } }

    private static func newer(_ tag: String) -> String? {
        let v = tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag
        return v.compare(current, options: .numeric) == .orderedDescending ? v : nil
    }

    /// 装了 LCSign 就能把安装包直接交给它
    static func lcsign(_ r: Release) -> URL? {
        guard let package = r.package, UIApplication.shared.canOpenURL(URL(string: "loadcontroller://import")!) else { return nil }
        var c = URLComponents(string: "loadcontroller://import")!
        c.queryItems = [.init(name: "url", value: package.absoluteString), .init(name: "name", value: "Awe_\(r.version).ipa")] + (r.sha256.map { [.init(name: "sha256", value: $0)] } ?? [])
        return c.url
    }

    /// 只要知道跳去哪，不用跟过去
    private final class StaysPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
    }
}

/// 特别小的一颗红点
struct NewsDot: View {
    static let size: CGFloat = 5
    var body: some View { Circle().fill(Color.brand).frame(width: Self.size, height: Self.size) }
}
