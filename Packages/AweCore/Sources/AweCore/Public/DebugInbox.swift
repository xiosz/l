// SPDX-License-Identifier: GPL-3.0-only
#if DEBUG
import Foundation

/// 没登录时看私信界面用的假数据：AWE_FIXTURE=1。只在调试版里，不联网
@MainActor
enum DebugInbox {
    static let isOn = ProcessInfo.processInfo.environment["AWE_FIXTURE"] == "1"

    static func install() {
        let names = ["林小满", "周末去看海", "阿岳", "陈橙", "木子", "老何修车", "Nina"]
        let says = ["那家店我也想去", "我：明天几点集合", "[视频] 在海边骑了一整天的车", "好", "[图片]", "到了给我打电话", "[表情]"]
        let ago: [Double] = [120, 3400, 9000, 90000, 180000, 400000, 2_600_000]
        let rows = names.indices.map { i in
            var c = DYIMConversation(id: "0:1:1:\(i + 2)", shortID: 1, type: i == 1 ? 2 : 1, ticket: "", name: i == 1 ? names[i] : "")
            var m = DYIMMessage(serverID: UInt64(i + 1), type: 7, sender: 9, createdMS: UInt64((Date.now.timeIntervalSince1970 - ago[i]) * 1000), content: "{\"text\":\"\(says[i])\"}")
            m.index = 1
            c.last = m
            c.peerUID = UInt64(i + 2)
            c.badge = [2, 0, 1, 0, 0, 0, 0][i]
            c.pinned = i == 0
            // 火花的几种样子：App 那份数据、网页那份数据、没有
            let now = Int(Date.now.timeIntervalSince1970)
            func app(_ days: Int, _ level: String, _ text: String) -> [String: String] {
                ["a:consecutive_chat_data": "{\"flame_infos\":[{\"days\":\(days - 1),\"start\":0,\"end\":\(now - 9),\"level\":\"normal\",\"text\":\"\"},{\"days\":\(days),\"start\":\(now - 9),\"end\":\(now + 9999),\"level\":\"\(level)\",\"text\":\"\(text)\"}]}"]
            }
            c.coreExt = [app(632, "normal|normal", ""), app(20, "recover_normal|couple", "重燃中 2/3"), app(330, "blue|mate", ""),
                         app(9, "to_recover|normal", "1 天后消失"), ["a:consecutive_chat": "116:\(now - 60):\(now + 9999):0:0", "a:consecutive_level": "purple"],
                         ["a:consecutive_chat": "620:\(now - 100_000):\(now + 9999):0:0"], [:]][i]
            c.muted = i == 1
            return Conversation(c, user: .init(uid: "\(i + 2)", sec: "s\(i)", name: names[i], avatar: ""), me: 1)
        }
        DYNativeIM.shared.selfUID = 1
        Inbox.shared.fixture(rows, strangers: [rows[4]])
    }

    static func fill(_ chat: Chat) {
        let now = UInt64(Date.now.timeIntervalSince1970 * 1000)
        func m(_ id: UInt64, _ from: UInt64, _ ago: UInt64, _ json: String, type: Int = 7) -> DYIMMessage {
            DYIMMessage(serverID: id, type: type, sender: from, createdMS: now - ago * 1000, content: json)
        }
        chat.fixture([
            m(1, 2, 90000, #"{"text":"周末有空吗"}"#),
            m(2, 1, 89900, #"{"text":"有，想去哪"}"#),
            m(3, 2, 3600, #"{"aweType":800,"itemId":"7721004098065989494","content_title":"在海边骑了一整天的车，风很大","content_name":"飘妹","cover_width":9,"cover_height":16}"#, type: 8),
            m(4, 2, 3590, #"{"text":"这个地方，离我们两个小时车程"}"#),
            m(5, 1, 3500, #"{"text":"可以[赞] 笑死[小丑][超人][喜羊羊]"}"#),
            m(6, 1, 3490, #"{"text":"我来看一下路线，顺便订个能看到海的房间。早上七点出发应该不会堵"}"#),
            m(7, 2, 130, #"{"text":"那家店我也想去"}"#),
            m(8, 2, 120, #"{"text":"你已添加对方为朋友，现在可以开始聊天了"}"#, type: 1),
        ], users: ["2": .init(uid: "2", sec: "s0", name: "林小满", avatar: "")])
    }
}
#endif
