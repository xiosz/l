// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Security

/// 登录快照放钥匙串，不同步。有的自签包用不了钥匙串，就放在 App 自己的目录里：开机解锁前读不了，不进备份
enum Vault {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "awe.session", kSecAttrAccount as String: "current"]
    private static let file = URL.applicationSupportDirectory.appending(path: "session.bin")

    static func write(_ d: Data) {
        let attrs: [String: Any] = [kSecValueData as String: d, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var st = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if st == errSecItemNotFound { st = SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil) }
        if st == errSecSuccess { try? FileManager.default.removeItem(at: file); return }
        DYLiveModel.log("DDSESSION 钥匙串用不了 \(st)，改存文件")
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            try d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var url = file, v = URLResourceValues()
            v.isExcludedFromBackup = true
            try url.setResourceValues(v)
        } catch { DYLiveModel.log("DDSESSION 存不下来 \((error as NSError).code)") }
    }

    static func read() -> Data? {
        var out: CFTypeRef?
        let st = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out)
        return st == errSecSuccess ? out as? Data : try? Data(contentsOf: file)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: file)
    }
}
