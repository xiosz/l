// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import CoreLocation
import MapKit

/// 现在在哪个城市。只要城市名，坐标不存也不发出去；上次的城市记在本机，打开就有
@MainActor
@Observable
final class Locator {
    static let shared = Locator()
    enum State { case idle, locating, denied, failed }

    private(set) var city: City?
    private(set) var state: State = .idle
    /// 自己挑过城市就不再跟着定位变
    @ObservationIgnored private var isChosen: Bool
    @ObservationIgnored private var hasLocated = false
    private static let key = "nearby.city", chosenKey = "nearby.chosen"

    private init() {
        let d = UserDefaults.standard
        city = d.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(City.self, from: $0) }
        isChosen = d.bool(forKey: Self.chosenKey)
    }

    func choose(_ c: City) { isChosen = true; set(c) }

    /// 第一次打开同城时定位，之后每次启动对一次
    func locateIfNeeded() async { if !isChosen, !hasLocated { await locate() } }

    func locate() async {
        guard state != .locating else { return }
        state = .locating
        // 系统的授权框由它弹
        let session = CLServiceSession(authorization: .whenInUse)
        defer { session.invalidate() }
        do {
            for try await u in CLLocationUpdate.liveUpdates() {
                if u.authorizationDenied || u.authorizationDeniedGlobally || u.authorizationRestricted { state = .denied; return }
                guard let l = u.location else { continue }
                guard let found = await Self.city(at: l) else { state = .failed; return }
                hasLocated = true
                isChosen = false
                state = .idle
                set(found)
                return
            }
            state = .failed
        } catch { state = .failed }
    }

    private func set(_ c: City) {
        city = c
        state = .idle
        UserDefaults.standard.set(try? JSONEncoder().encode(c), forKey: Self.key)
        UserDefaults.standard.set(isChosen, forKey: Self.chosenKey)
    }

    private static func city(at l: CLLocation) async -> City? {
        guard let r = MKReverseGeocodingRequest(location: l) else { return nil }
        r.preferredLocale = Locale(identifier: "zh_CN")
        guard let a = try? await r.mapItems.first?.addressRepresentations else { return nil }
        return a.cityName.flatMap(City.init(named:)) ?? a.cityWithContext.flatMap(City.init(named:))
    }
}
