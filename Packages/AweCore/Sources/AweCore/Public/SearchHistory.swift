// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation

/// 搜过的词，只存在本机
@MainActor
@Observable
public final class SearchHistory {
    public static let shared = SearchHistory()
    public private(set) var words: [String]
    private static let key = "awe.search.history", limit = 20

    private init() { words = UserDefaults.standard.stringArray(forKey: Self.key) ?? [] }

    public func add(_ word: String) { save(([word] + words.filter { $0 != word }).prefix(Self.limit).map { $0 }) }
    public func remove(_ word: String) { save(words.filter { $0 != word }) }
    public func clear() { save([]) }

    private func save(_ w: [String]) {
        words = w
        UserDefaults.standard.set(w, forKey: Self.key)
    }
}
