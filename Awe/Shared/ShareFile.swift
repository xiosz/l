// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// 点了先在后台把文件写好，这一行转着圈；写好了再弹系统分享，从这一行弹出来。
/// 不用 ShareLink 现写：系统会在主线程上等文件，写文件的那步又要用主线程，互相等到超时，整个界面卡住好几秒
struct ShareFileButton: View {
    let title: String
    let make: () async throws -> URL
    @Environment(Router.self) private var router
    @State private var isWorking = false
    @State private var ready: URL?

    var body: some View {
        Button {
            guard !isWorking else { return }
            isWorking = true
            Task {
                do { ready = try await make() } catch { isWorking = false; router.handle(error) }
            }
        } label: {
            HStack { Text(title); Spacer(); if isWorking { ProgressView() } }.contentShape(.rect)
        }
        .background { SharePresenter(file: $ready) { isWorking = false } }
        .sensoryFeedback(.selection, trigger: isWorking) { _, on in on }
    }
}

/// 有文件了就弹系统分享，箭头指着自己垫着的那一块
struct SharePresenter: UIViewRepresentable {
    @Binding var file: URL?
    /// 不能留着的文件，分享面板一关就删
    var once = false
    var shown: () -> Void = {}
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ v: UIView, context: Context) {
        guard let file else { return }
        Task { @MainActor in
            guard self.file != nil else { return }
            self.file = nil
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            if once { sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: file) } }
            sheet.popoverPresentationController?.sourceView = v
            sheet.popoverPresentationController?.sourceRect = v.bounds
            await v.presentOnTop(sheet)
            shown()
        }
    }
}
