// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import os
import UIKit

/// 日志。只存在本机，最多两份各 1MB，新的顶掉旧的；用户在设置里导出才会离开手机
enum DYLiveModel {
    private static let queue = DispatchQueue(label: "awe.log", qos: .utility)
    private static let isEchoing = ProcessInfo.processInfo.environment["AWE_LOG"] == "1"
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var size = 0
    static let current = URL.cachesDirectory.appending(path: "awe.log"), previous = URL.cachesDirectory.appending(path: "awe.old.log")
    nonisolated(unsafe) private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func log(_ s: @autoclosure () -> String) {
        let line = s(), now = Date.now
        #if DEBUG
        if isEchoing { print(line) }
        #endif
        queue.async {
            if handle == nil {
                if !FileManager.default.fileExists(atPath: current.path) { FileManager.default.createFile(atPath: current.path, contents: nil) }
                handle = try? FileHandle(forWritingTo: current)
                size = Int((try? handle?.seekToEnd()) ?? 0)
            }
            let d = Data((clock.string(from: now) + " " + line.prefix(600) + "\n").utf8)
            try? handle?.write(contentsOf: d)
            size += d.count
            guard size > 1_000_000 else { return }
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: current, to: previous)
        }
    }

    static func flushed<T>(_ body: () -> T) -> T { queue.sync(execute: body) }
}

func ddWrite(_ s: @autoclosure () -> String) { DYLiveModel.log(s()) }

/// 导出给人看的诊断日志
public enum Diagnostics {
    /// 凭据、手机号、账号标识都抹掉
    nonisolated(unsafe) private static let secrets: [(NSRegularExpression, String)] = [
        (#"(?i)\b(sessionid\w*|sid_\w+|uid_tt\w*|ssid\w*|ms_?token|a_bogus|x-bogus|ticket|ts_?sign|csrf\w*|token|sec_?u?id|sec_user_id|verifyfp|fp|ttwid|odin_tt|s_v_web_id|uifid|cookie|note|text)(["']?\s*[=:]\s*["']?)[^\s&"',;}]+"#, "$1$2…"),
        (#"MS4wLjAB[\w-]+"#, "…"),
        (#"(?<!\d)1[3-9]\d{9}(?!\d)"#, "…"),
        (#"[A-Za-z0-9+/_-]{48,}={0,2}"#, "…"),
        (#"(https?://[^\s?]+)\?\S+"#, "$1?…"),
    ].map { (try! NSRegularExpression(pattern: $0), $1) }

    static func redact(_ s: String) -> String {
        secrets.reduce(s) { $1.0.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: $1.1) }
    }

    private static let model: String = {
        var machine = utsname()
        uname(&machine)
        return withUnsafeBytes(of: &machine.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    @MainActor public static func export() async throws -> URL {
        let info = Bundle.main.infoDictionary ?? [:], client = AweClient.shared
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let head = """
        Awe \(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))
        \(model) iOS \(UIDevice.current.systemVersion)
        窗口 \(Int(window?.bounds.width ?? 0))×\(Int(window?.bounds.height ?? 0)) 边距 \(window?.safeAreaInsets ?? .zero)
        登录 \(client.session) 资料 \(client.me != nil) 原生票据 \(DYNativeTicket.hasTicket) 蜂窝 \(DYNetPath.shared.cellular)
        导出 \(Date.now.formatted(date: .numeric, time: .standard))

        """
        return try await Task.detached {
            let body = DYLiveModel.flushed { [DYLiveModel.previous, DYLiveModel.current].compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined() }
            let url = URL.temporaryDirectory.appending(path: "Awe_log_\(Int(Date.now.timeIntervalSince1970)).txt")
            try (head + redact(body)).write(to: url, atomically: true, encoding: .utf8)
            return url
        }.value
    }
}
