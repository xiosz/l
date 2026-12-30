// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// 用户主页的直播状态：走公开的直播网页接口，只读、不带账号 Cookie。
@MainActor
enum DYLiveStatus {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.timeoutIntervalForRequest = 8
        return URLSession(configuration: c)
    }()

    static func room(sec: String) async -> DYLiveRoom? {
        guard !sec.isEmpty, let body = await fetchRoom(sec: sec) else {
            DYLiveModel.log("DDLIVEPROFILE live=0")
            return nil
        }
        guard let room = await liveRoom(body, sec: sec) else {
            DYLiveModel.log("DDLIVEPROFILE live=0")
            return nil
        }
        DYLiveModel.log("DDLIVEPROFILE live=1")
        return room
    }

    private static func fetchRoom(sec: String) async -> [String: Any]? {
        var comps = URLComponents(string: "https://live.douyin.com/webcast/room/info_by_user/")
        comps?.queryItems = [
            URLQueryItem(name: "aid", value: "6383"),
            URLQueryItem(name: "app_name", value: "douyin_web"),
            URLQueryItem(name: "live_id", value: "1"),
            URLQueryItem(name: "device_platform", value: "web"),
            URLQueryItem(name: "sec_user_id", value: sec),
            URLQueryItem(name: "enter_from", value: "web_live"),
            URLQueryItem(name: "identity", value: "audience"),
            URLQueryItem(name: "cookie_enabled", value: "true"),
            URLQueryItem(name: "language", value: "zh-CN"),
            URLQueryItem(name: "browser_language", value: "zh-CN"),
            URLQueryItem(name: "browser_platform", value: "MacIntel"),
            URLQueryItem(name: "browser_name", value: "Safari"),
            URLQueryItem(name: "browser_version", value: "26.0"),
            URLQueryItem(name: "os_name", value: "Mac OS"),
            URLQueryItem(name: "os_version", value: "10.15.7"),
            URLQueryItem(name: "screen_width", value: "1440"),
            URLQueryItem(name: "screen_height", value: "900"),
        ]
        guard let url = comps?.url, let json = await fetchJSON(url) else { return nil }
        if let code = intValue(json["status_code"]), code != 0 { return nil }
        guard let data = json["data"] as? [String: Any], !data.isEmpty else { return nil }
        var body = data
        if let arr = body["data"] as? [Any], let first = arr.first as? [String: Any] {
            body = first
        } else if let room = body["room"] as? [String: Any], body["status"] == nil {
            body = room
        }
        guard intValue(body["status"]) == 2 else { return nil }
        return body
    }

    private static func liveRoom(_ body: [String: Any], sec: String) async -> DYLiveRoom? {
        let owner = body["owner"] as? [String: Any] ?? [:]
        let roomID = stringValue(body["id_str"]) ?? stringValue(body["id"]) ?? ""
        guard !roomID.isEmpty else { return nil }

        let stream = body["stream_url"] as? [String: Any] ?? [:]
        let flv = compatibleFLV(stream)
        guard !flv.isEmpty else { return nil }
        var hls = stringMap(stream["hls_pull_url_map"])
        if hls.isEmpty, let url = stringValue(stream["hls_pull_url"]), !url.isEmpty { hls["SD1"] = url }

        let ownerSec = stringValue(owner["sec_uid"]) ?? stringValue(owner["sec_user_id"]) ?? sec
        let ownerUID = stringValue(owner["id_str"]) ?? stringValue(owner["id"]) ?? stringValue(body["owner_user_id"])
        let ownerName = stringValue(owner["nickname"]) ?? ""
        let avatar = firstURL(owner["avatar_thumb"]) ?? firstURL(owner["avatar_medium"]) ?? firstURL(owner["avatar_large"])
        let cover = firstURL(body["cover"]) ?? firstURL(body["auto_cover"])
        let stats = body["stats"] as? [String: Any] ?? [:]
        let viewers = stringValue(stats["user_count_str"]) ?? stringValue(stats["user_count"])
            ?? stringValue(body["user_count_str"]) ?? stringValue(body["user_count"]) ?? ""
        let followInfo = owner["follow_info"] as? [String: Any]
        let follow = intValue(followInfo?["follow_status"]) ?? intValue(owner["follow_status"]) ?? 0
        let orientation = intValue(stream["stream_orientation"]) ?? 0
        let portrait = orientation != 2
        let def = stringValue(stream["default_resolution"])

        var webRid = stringValue(owner["web_rid"]) ?? stringValue(body["web_rid"]) ?? ""
        if !isWebRid(webRid) { webRid = await resolveWebRid(roomID: roomID, sec: ownerSec) ?? "" }

        return DYLiveRoom(
            id: roomID,
            webRid: webRid,
            title: stringValue(body["title"]) ?? "",
            owner: ownerName,
            avatar: avatar,
            cover: cover,
            viewers: viewers,
            hls: hls,
            flv: flv,
            portrait: portrait,
            def: def,
            ownerSec: ownerSec.isEmpty ? nil : ownerSec,
            ownerUID: ownerUID,
            ownerFollow: follow
        )
    }

    /// 公开作品数据里只有内部房间号；再从分享页数据里取直播间号（web_rid）
    private static func resolveWebRid(roomID: String, sec: String) async -> String? {
        var comps = URLComponents(string: "https://webcast.amemv.com/webcast/room/reflow/info/")
        comps?.queryItems = [
            URLQueryItem(name: "type_id", value: "0"),
            URLQueryItem(name: "live_id", value: "1"),
            URLQueryItem(name: "room_id", value: roomID),
            URLQueryItem(name: "sec_user_id", value: sec),
            URLQueryItem(name: "version_code", value: "99.99.99"),
            URLQueryItem(name: "app_id", value: "1128"),
            URLQueryItem(name: "aid", value: "6383"),
            URLQueryItem(name: "device_platform", value: "web"),
        ]
        if let url = comps?.url, let json = await fetchJSON(url),
           let data = json["data"] as? [String: Any],
           let room = data["room"] as? [String: Any] {
            if let rid = stringValue(room["web_rid"]), isWebRid(rid) { return rid }
            if let owner = room["owner"] as? [String: Any],
               let rid = stringValue(owner["web_rid"]), isWebRid(rid) { return rid }
        }
        // 兜底：分享页 HTML 的服务端数据里也有 webRid
        var html = URLComponents(string: "https://webcast.amemv.com/douyin/webcast/reflow/\(roomID)")
        html?.queryItems = [URLQueryItem(name: "sec_user_id", value: sec)]
        guard let url = html?.url else { return nil }
        var r = URLRequest(url: url)
        r.setValue(DouyinWeb.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://live.douyin.com/", forHTTPHeaderField: "Referer")
        guard let (d, resp) = try? await session.data(for: r),
              let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode),
              let text = String(data: d, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"webRid\\?"\s*:\s*\\?"(\d{5,20})"#),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(m.range(at: 1), in: text) else { return nil }
        let rid = String(text[range])
        return isWebRid(rid) ? rid : nil
    }

    private static func fetchJSON(_ url: URL) async -> [String: Any]? {
        var r = URLRequest(url: url)
        r.setValue(DouyinWeb.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://live.douyin.com/", forHTTPHeaderField: "Referer")
        r.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        guard let (d, resp) = try? await session.data(for: r),
              let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode),
              let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return json
    }

    private static func compatibleFLV(_ stream: [String: Any]) -> [String: String] {
        var map = stringMap(stream["flv_pull_url"])
        var locked = Set<String>()
        if let sdk = stream["live_core_sdk_data"] as? [String: Any],
           let pull = sdk["pull_data"] as? [String: Any] {
            var streamData: Any? = pull["stream_data"]
            if let s = streamData as? String, let data = s.data(using: .utf8) {
                streamData = try? JSONSerialization.jsonObject(with: data)
            }
            if let sd = streamData as? [String: Any], let groups = sd["data"] as? [String: Any] {
                for (_, group) in groups {
                    guard let entries = group as? [String: Any] else { continue }
                    for (name, value) in entries {
                        guard let e = value as? [String: Any], let url = e["flv"] as? String, !url.isEmpty else { continue }
                        let encrypted = (e["enableEncryption"] as? NSNumber)?.boolValue ?? false
                        if encrypted { locked.insert(url) } else if map.isEmpty { map[name] = url }
                    }
                }
            }
        }
        return map.filter { !locked.contains($0.value) }
    }

    private static func stringMap(_ value: Any?) -> [String: String] {
        guard let d = value as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in d {
            if let s = stringValue(v), !s.isEmpty { out[k] = s }
        }
        return out
    }

    private static func firstURL(_ value: Any?) -> String? {
        if let s = value as? String { return s.hasPrefix("http") ? s : nil }
        if let arr = value as? [Any] {
            for item in arr { if let url = firstURL(item) { return url } }
        }
        if let d = value as? [String: Any] {
            if let url = firstURL(d["url_list"]) { return url }
        }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func isWebRid(_ value: String) -> Bool {
        guard value.count >= 5, value.count <= 20 else { return false }
        return value.allSatisfy(\.isNumber)
    }
}
