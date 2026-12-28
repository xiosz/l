// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 火花：连着聊了几天。数据就在会话自带的扩展字段里，图标和颜色用官方网页私信的那份配置
public struct Streak: Codable, Hashable, Sendable {
    /// 632、重燃中 2/3、1 天后消失
    public let text: String
    public let icon: URL?
    /// 0xFF5E00，空的是灰字
    public let color: UInt32?

    private struct Looks: Decodable { let icons: [String: String]; let colors: [String: String] }
    private static let looks: Looks = Bundle.module.url(forResource: "Flames", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(Looks.self, from: Data(contentsOf: $0)) } ?? Looks(icons: [:], colors: [:])

    /// level 可能是 normal，也可能带关系：normal|couple。relation 是单独给的关系
    private init(text: String, level: String, relation: String) {
        let base = level.split(separator: "|").first.map(String.init) ?? level
        let keys = [level, "\(base)|\(relation)", "\(base)|normal", base, "gray|normal"]
        self.text = text
        icon = keys.lazy.compactMap { Self.looks.icons[$0] }.first.flatMap(URL.init(string:))
        color = keys.dropLast().lazy.compactMap { Self.looks.colors[$0] }.first.flatMap { UInt32($0, radix: 16) }
    }

    init?(ext: [String: String], now: Date = .now) {
        let t = now.timeIntervalSince1970
        // App 用的这份最全：分好几段时间，每段该显示什么服务器都写好了
        if let raw = ext["a:consecutive_chat_data"], let o = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
           let list = o["flame_infos"] as? [[String: Any]], !list.isEmpty {
            func seconds(_ v: Any?) -> Double { let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) ?? 0; return n > 1e11 ? n / 1000 : n }
            if (o["disable_consecutive_chat"] as? NSNumber)?.boolValue == true { return nil }
            guard let hit = list.first(where: { seconds($0["start"]) <= t && t < seconds($0["end"]) }) else { return nil }
            let days = Int(seconds(hit["days"])), said = (hit["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !said.isEmpty || days > 0 else { return nil }
            let relation = (o["consecutive_relation_info"] as? [String: Any])?["type"] as? String ?? "normal"
            self.init(text: said.isEmpty ? String(days) : said, level: hit["level"] as? String ?? "normal", relation: relation)
            return
        }
        // 网页用的那份：天数:上次互聊:到期:…
        let p = (ext["a:consecutive_chat"] ?? "").split(separator: ":", omittingEmptySubsequences: false).map { Double($0) ?? 0 }
        if p.count == 5, p[1] < t, t < p[2], p[0] > 0 {
            let days = String(Int(p[0])), gap = t - p[1]
            if Calendar.current.isDate(Date(timeIntervalSince1970: p[1]), inSameDayAs: now) {
                self.init(text: days, level: ext["a:consecutive_level"] ?? "normal", relation: "normal")
                return
            }
            if gap < 5 * 86400 { self.init(text: gap < 2 * 86400 ? days : "重燃中", level: "gray", relation: "normal"); return }
        }
        // 刚成为好友
        let q = (ext["a:consecutive_chat_pre"] ?? "").split(separator: ":").map(String.init)
        guard q.count == 3, q[0] == "newFriend", t <= Double(q[1]) ?? 0 else { return nil }
        self.init(text: "新朋友", level: "newFriend", relation: "normal")
    }
}
