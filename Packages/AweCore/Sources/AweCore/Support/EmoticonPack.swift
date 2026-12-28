// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

/// 抖音 App 自己下载的表情包：一份清单加几百张小图
struct EmoticonPack: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let code: String
        let file: String
        /// 出现在面板里。限时和别的 App 专用的不列，但别人发了照样要换成图
        let isListed: Bool
    }

    let id: Int
    let entries: [Entry]
    var folder: URL { Self.root.appending(path: "\(id)") }

    private static let root = URL.applicationSupportDirectory.appending(path: "Emoticons")
    private static let list = "list.json"

    /// 上次存下来的。清单最后才写，有清单就说明图片是全的
    static var saved: EmoticonPack? {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.compactMap(Int.init).sorted(by: >) ?? []
        return ids.lazy.compactMap { id in
            (try? Data(contentsOf: root.appending(path: "\(id)/\(list)"))).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
        }.first
    }

    /// 抖音现在用的那一份。跟存着的一样就不再下载；连不上时返回 nil
    @concurrent static func latest() async -> EmoticonPack? {
        struct Reply: Decodable {
            struct Pack: Decodable { let id: Int, md5: String, resource_url: URL }
            let ios_emoji_resource: Pack
        }
        for host in ["aweme.snssdk.com", "api.amemv.com"] {
            let api = URL(string: "https://\(host)/aweme/v1/im/resources/emoji/?aid=1128&app_name=aweme&device_platform=iphone&version_code=416000")!
            guard let (d, _) = try? await URLSession.shared.data(from: api), let r = try? JSONDecoder().decode(Reply.self, from: d).ios_emoji_resource else { continue }
            if let have = saved, have.id == r.id { return have }
            guard let (zip, _) = try? await URLSession.shared.data(from: r.resource_url),
                  Insecure.MD5.hash(data: zip).map({ String(format: "%02x", $0) }).joined() == r.md5.lowercased() else { continue }
            return Zip(zip).flatMap { unpack($0, id: r.id) }
        }
        return nil
    }

    private static func unpack(_ zip: Zip, id: Int) -> EmoticonPack? {
        struct Group: Decodable {
            struct Emoticon: Decodable { let desc: String, image: String, hide: Bool?, time_limited: Bool?, visible_appid: [Int]? }
            let emoticons: [Emoticon]
        }
        guard let d = zip.file("emoticon.plist"), let groups = try? PropertyListDecoder().decode([Group].self, from: d) else { return nil }
        let all = groups.flatMap(\.emoticons)
        let fm = FileManager.default, folder = root.appending(path: "\(id)")
        try? fm.removeItem(at: folder)
        guard (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        // 官方面板里的在前；撤下但长期有效的（比如 [小丑]）接在后面
        let shown = all.filter { $0.hide != true }
        let rest = all.filter { $0.hide == true }
        let entries = (shown + rest).enumerated().compactMap { i, e -> Entry? in
            // 存成序号，不拿包里的名字当路径
            guard let png = zip.file("Emoticons.bundle/\(e.image)@3x.png"), (try? png.write(to: folder.appending(path: "\(i)"))) != nil else { return nil }
            return Entry(code: "[\(e.desc)]", file: "\(i)", isListed: e.hide != true || (e.time_limited != true && e.visible_appid?.isEmpty != false))
        }
        let pack = EmoticonPack(id: id, entries: entries)
        guard !entries.isEmpty, (try? JSONEncoder().encode(pack).write(to: folder.appending(path: list), options: .atomic)) != nil else { return nil }
        var kept = root, flag = URLResourceValues()
        flag.isExcludedFromBackup = true
        try? kept.setResourceValues(flag)
        // 新的存好了才清掉旧的
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent != "\(id)" { try? fm.removeItem(at: old) }
        return pack
    }
}
