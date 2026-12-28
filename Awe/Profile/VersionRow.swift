// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 版本号。彩蛋：在上面不停地狂戳十秒，底色从左填到右，手一停就退回去。
/// 填满以后，登录着是导出登录凭据，没登录是导入
struct VersionRow: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var began: Date?
    @State private var pokes = 0
    @State private var progress = 0.0
    /// 填满了，等手停下来再问，不然多出来的几下会把弹框点掉
    @State private var isFull = false
    @State private var asks = false
    @State private var file: URL?
    @State private var asksImport = false
    @State private var picks = false
    @State private var isSigningIn = false
    private static let seconds = 10.0, pause = 0.5
    private static let motor = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        LabeledContent("版本") { if isSigningIn { ProgressView() } else { Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") } }
            .contentShape(.rect)
            .onTapGesture(perform: poke)
            .listRowBackground(Color.card.overlay(alignment: .leading) { Color.primary.opacity(0.1).scaleEffect(x: progress, anchor: .leading) })
            .background { SharePresenter(file: $file, once: true) }
            .background { FilePicker(isShown: $picks, types: [.json]) { signIn(with: $0) } }
            .background {
                Color.clear.confirmationDialog("导入登录凭据？", isPresented: $asksImport, titleVisibility: .visible) { Button("选择文件") { picks = true } }
            }
            .confirmationDialog("导出登录凭据？", isPresented: $asks, titleVisibility: .visible) {
                Button("导出", role: .destructive) { Task { do { file = try await client.exportLogin() } catch { router.handle(error) } } }
            } message: { Text("请勿泄露给他人") }
            // 停手了就退回去
            .task(id: pokes) {
                try? await Task.sleep(for: .seconds(Self.pause))
                guard !Task.isCancelled, began != nil else { return }
                began = nil
                withAnimation(.smooth(duration: 0.5)) { progress = 0 }
                guard isFull else { return }
                isFull = false
                if client.session == .signedIn { asks = true } else { asksImport = true }
            }
    }

    private func signIn(with data: Data) {
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do { try await client.importLogin(data); router.say("登录成功") } catch { router.say(error.localizedDescription) }
        }
    }

    private func poke() {
        let start = began ?? .now
        began = start
        pokes += 1
        guard !isFull else { return }
        let done = Date.now.timeIntervalSince(start) / Self.seconds
        Self.motor.impactOccurred(intensity: 0.4 + 0.6 * min(done, 1))
        withAnimation(.linear(duration: 0.15)) { progress = min(done, 1) }
        if done >= 1 {
            isFull = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}
