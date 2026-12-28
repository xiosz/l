// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI
import UIKit

/// 一份草稿和它的输入框。文字里的 [捂脸] 在框里显示成图，`text` 拿到的始终是代码
@MainActor
@Observable
final class Draft {
    fileprivate(set) var text = ""
    fileprivate(set) var isFocused = false
    /// 光标前面正在打的「@谁」，不含 @
    fileprivate(set) var mention: String?
    @ObservationIgnored fileprivate weak var view: EmoticonTextView?
    /// 输入框还没出现就要求弹键盘的，出现时补上
    @ObservationIgnored fileprivate var wantsFocus = false

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    func focus() { if let view, view.window != nil { view.becomeFirstResponder() } else { wantsFocus = true } }
    func blur() { wantsFocus = false; view?.resignFirstResponder() }
    func insert(_ code: String) { if let view { view.insert(code) } else { text += code } }
    func deleteBackward() { view?.deleteBackward() }
    func complete(mention name: String) { view?.complete(mention: name) }
    func clear() { text = ""; mention = nil; view?.show("") }
}

struct EmoticonField: UIViewRepresentable {
    let draft: Draft
    let placeholder: String
    var maxLines = 5
    /// 键盘上的「发送」
    var submit: () -> Void

    func makeUIView(context: Context) -> EmoticonTextView {
        let v = EmoticonTextView()
        v.draft = draft
        draft.view = v
        v.show(draft.text)
        return v
    }

    func updateUIView(_ v: EmoticonTextView, context: Context) {
        v.submit = submit
        v.hint.text = placeholder
        v.accessibilityLabel = placeholder
        // 读一下，字数一变就重新量高度
        _ = draft.text
    }

    func sizeThatFits(_ p: ProposedViewSize, uiView v: EmoticonTextView, context: Context) -> CGSize? {
        guard let width = p.width, width > 0, width < .infinity else { return nil }
        let line = v.base.lineHeight, full = ceil(v.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let limit = ceil(line * CGFloat(maxLines))
        v.isScrollEnabled = full > limit + 1
        return CGSize(width: width, height: min(max(full, ceil(line)), limit))
    }
}

final class EmoticonTextView: UITextView, UITextViewDelegate {
    /// 占位的图片，记着自己是哪个代码
    private final class Glyph: NSTextAttachment {
        var code = ""
    }

    fileprivate weak var draft: Draft?
    fileprivate var submit: () -> Void = {}
    fileprivate let hint = UILabel()
    fileprivate let base = UIFont.preferredFont(forTextStyle: .body)
    private var style: [NSAttributedString.Key: Any] { [.font: base, .foregroundColor: UIColor.label] }
    private static let pattern = try! NSRegularExpression(pattern: #"\[[^\[\]\s]{1,8}\]"#)

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        isScrollEnabled = false
        showsVerticalScrollIndicator = false
        tintColor = .label
        returnKeyType = .send
        enablesReturnKeyAutomatically = true
        typingAttributes = style
        font = base
        hint.font = base
        hint.textColor = .placeholderText
        addSubview(hint)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        Emoticons.shared.loadIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        hint.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ceil(base.lineHeight))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let draft, draft.wantsFocus else { return }
        draft.wantsFocus = false
        becomeFirstResponder()
    }

    // MARK: 代码和图互换

    fileprivate func show(_ s: String) {
        attributedText = render(s)
        changed()
    }

    fileprivate func insert(_ code: String) {
        let at = selectedRange
        textStorage.replaceCharacters(in: at, with: render(code))
        selectedRange = NSRange(location: at.location + render(code).length, length: 0)
        changed()
        scrollRangeToVisible(selectedRange)
    }

    /// 认识的代码换成图，不认识的照原样当文字
    private func render(_ s: String) -> NSAttributedString {
        let out = NSMutableAttributedString(string: s, attributes: style)
        for m in Self.pattern.matches(in: s, range: NSRange(location: 0, length: out.length)).reversed() {
            let code = (s as NSString).substring(with: m.range)
            guard let url = Emoticons.shared.urls[code] else { continue }
            out.replaceCharacters(in: m.range, with: glyph(code, url))
        }
        return out
    }

    private func glyph(_ code: String, _ url: URL) -> NSAttributedString {
        let g = Glyph(), side = ceil(base.pointSize * 1.25)
        g.code = code
        g.bounds = CGRect(x: 0, y: (base.capHeight - side) / 2, width: side, height: side)
        if let hit = ImageStore.shared.cached(url, pixels: 96) { g.image = hit } else {
            g.image = UIImage()
            Task { [weak self] in
                guard let image = await ImageStore.shared.image(url, pixels: 96), let self else { return }
                g.image = image
                self.textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: self.textStorage.length)) { v, r, _ in
                    if v as? Glyph === g { self.textStorage.edited(.editedAttributes, range: r, changeInLength: 0) }
                }
            }
        }
        let s = NSMutableAttributedString(attachment: g)
        s.addAttributes(style, range: NSRange(location: 0, length: s.length))
        return s
    }

    private func plain(_ a: NSAttributedString) -> String {
        var out = ""
        a.enumerateAttribute(.attachment, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if let g = v as? Glyph { out += g.code } else { out += a.attributedSubstring(from: r).string }
        }
        return out.replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    private func changed() {
        typingAttributes = style
        hint.isHidden = textStorage.length > 0
        let s = plain(textStorage)
        if draft?.text != s { draft?.text = s }
        let m = mentionRange.map { (textStorage.string as NSString).substring(with: $0) }.map { String($0.dropFirst()) }
        if draft?.mention != m { draft?.mention = m }
        invalidateIntrinsicContentSize()
    }

    // MARK: @

    /// 光标前最近的一个 @ 到光标，中间没有空格才算
    private var mentionRange: NSRange? {
        let s = textStorage.string as NSString, caret = min(selectedRange.location, s.length)
        let at = s.range(of: "@", options: .backwards, range: NSRange(location: 0, length: caret))
        guard at.location != NSNotFound else { return nil }
        let r = NSRange(location: at.location, length: caret - at.location)
        return r.length <= 21 && s.rangeOfCharacter(from: .whitespacesAndNewlines, range: r).location == NSNotFound ? r : nil
    }

    fileprivate func complete(mention name: String) {
        guard let r = mentionRange else { return }
        unmarkText()
        let s = NSAttributedString(string: "@\(name) ", attributes: style)
        textStorage.replaceCharacters(in: r, with: s)
        selectedRange = NSRange(location: r.location + s.length, length: 0)
        changed()
    }

    // MARK: 系统的回调

    func textViewDidChange(_ v: UITextView) {
        // 拼音还没选字时不动它
        if markedTextRange == nil { adoptTypedCodes() }
        changed()
    }

    /// 粘贴或手打进来的代码也换成图
    private func adoptTypedCodes() {
        let s = textStorage.string
        guard s.contains("[") else { return }
        var caret = selectedRange.location
        for m in Self.pattern.matches(in: s, range: NSRange(location: 0, length: textStorage.length)).reversed() {
            let code = (s as NSString).substring(with: m.range)
            guard let url = Emoticons.shared.urls[code] else { continue }
            let g = glyph(code, url)
            textStorage.replaceCharacters(in: m.range, with: g)
            if caret >= NSMaxRange(m.range) { caret -= m.range.length - g.length }
        }
        selectedRange = NSRange(location: min(caret, textStorage.length), length: 0)
    }

    func textView(_ v: UITextView, shouldChangeTextIn range: NSRange, replacementText s: String) -> Bool {
        guard s == "\n" else { return true }
        submit()
        return false
    }

    func textViewDidBeginEditing(_ v: UITextView) { draft?.isFocused = true }
    func textViewDidEndEditing(_ v: UITextView) { draft?.isFocused = false }

    /// 拷出去的是代码，不是看不见的图片占位符
    override func copy(_ sender: Any?) { UIPasteboard.general.string = plain(textStorage.attributedSubstring(from: selectedRange)) }
    override func cut(_ sender: Any?) {
        copy(sender)
        textStorage.deleteCharacters(in: selectedRange)
        selectedRange = NSRange(location: selectedRange.location, length: 0)
        changed()
    }
    override func paste(_ sender: Any?) { if let s = UIPasteboard.general.string { insertText(s) } }
}
