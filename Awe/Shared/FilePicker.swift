// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UniformTypeIdentifiers

/// 选一个文件。用系统的文档选择器，不用 fileImporter：自签名安装的包里它选不了文件
struct FilePicker: UIViewRepresentable {
    @Binding var isShown: Bool
    let types: [UTType]
    /// 给的是拷进来的一份，读完就删
    let picked: (Data) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var picked: (Data) -> Void = { _ in }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            defer { try? FileManager.default.removeItem(at: url) }
            picked((try? Data(contentsOf: url)) ?? Data())
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ v: UIView, context: Context) {
        let c = context.coordinator
        c.picked = picked
        guard isShown else { return }
        Task { @MainActor in
            guard isShown else { return }
            isShown = false
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = c
            await v.presentOnTop(picker)
        }
    }
}

extension UIView {
    /// 从最上面那层弹出来。刚点过的确认框还没收完时先等着，弹在它身上会跟着一起没了
    func presentOnTop(_ vc: UIViewController) async {
        while let top = topPresenter, top is UIAlertController || top.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
        topPresenter?.present(vc, animated: true)
    }

    /// 最上面那一层，正在收的不算
    private var topPresenter: UIViewController? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
