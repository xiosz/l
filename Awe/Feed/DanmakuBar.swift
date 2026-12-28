// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 弹幕按钮：标题左上方淡淡的一个「弹」，不抢画面，关掉时划一道。点开是开关、设置和发弹幕
struct DanmakuSwitch: View {
    /// 去写弹幕
    let write: () -> Void
    @State private var showsOptions = false

    var body: some View {
        let isOn = DanmakuSettings.shared.isOn
        Button { showsOptions = true } label: {
            Text("弹").font(.system(size: 11, weight: .medium))
                .frame(width: 21, height: 17)
                .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(lineWidth: 1) }
                .overlay { if !isOn { Capsule().frame(width: 1, height: 23).rotationEffect(.degrees(52)).transition(.scale.combined(with: .opacity)) } }
                .foregroundStyle(.white.opacity(isOn ? 0.6 : 0.4))
                .shadow(color: .black.opacity(0.3), radius: 1.5)
                // 看着小，点的范围照样够
                .frame(width: 44, height: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.2), value: isOn)
        .popover(isPresented: $showsOptions) { options }
        .accessibilityLabel("弹幕")
        .accessibilityValue(isOn ? "开" : "关")
    }

    private var options: some View {
        @Bindable var settings = DanmakuSettings.shared
        return VStack(spacing: 14) {
            Toggle("弹幕", isOn: $settings.isOn.animation(.smooth(duration: 0.25))).tint(.green).fontWeight(.semibold)
            if settings.isOn { DanmakuOptions() }
            Button { showsOptions = false; write() } label: {
                Label("发弹幕", systemImage: "square.and.pencil").font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44).background(.primary.opacity(0.1), in: .capsule).contentShape(.capsule)
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline)
        .padding(18)
        .frame(width: 290)
        .sensoryFeedback(.selection, trigger: settings.isOn)
        .presentationCompactAdaptation(.popover)
        .preferredColorScheme(.dark)
    }
}

/// 密度、字号、不透明度、位置、颜色。按钮里和设置页里是同一份
struct DanmakuOptions: View {
    var body: some View {
        @Bindable var s = DanmakuSettings.shared
        LabeledContent("行数") { LaneStepper(lanes: $s.lanes) }
        LabeledContent("字号") { Slider(value: $s.fontSize, in: DanmakuSettings.fontSizes, step: 1).frame(maxWidth: 170) }
        LabeledContent("不透明度") { Slider(value: $s.opacity, in: DanmakuSettings.opacities).frame(maxWidth: 170) }
        LabeledContent {
            Slider(value: $s.vertical, in: DanmakuSettings.verticals).frame(maxWidth: 170)
        } label: { Text("位置") } 
        LabeledContent("颜色") { DanmakuColors(settings: s) }
    }
}

/// 行数步进器：— 4 ＋
private struct LaneStepper: View {
    @Binding var lanes: Int
    private let range = DanmakuSettings.laneRange
    var body: some View {
        HStack(spacing: 0) {
            key("minus") { lanes = max(lanes - 1, range.lowerBound) }.disabled(lanes <= range.lowerBound)
            Text("\(lanes)").font(.subheadline.weight(.semibold)).monospacedDigit().frame(minWidth: 32)
            key("plus") { lanes = min(lanes + 1, range.upperBound) }.disabled(lanes >= range.upperBound)
        }
        .background(.primary.opacity(0.08), in: .capsule)
        .sensoryFeedback(.selection, trigger: lanes)
    }

    private func key(_ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).frame(width: 42, height: 32).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 取色器选任意颜色，旁边两个特殊项：随机（一条一色）、彩虹（渐变）
private struct DanmakuColors: View {
    let settings: DanmakuSettings
    var body: some View {
        HStack(spacing: 14) {
            ColorPicker(selection: picked, supportsOpacity: false) { Text("弹幕颜色") }
                .labelsHidden()
                .overlay { Circle().strokeBorder(.white, lineWidth: 2).opacity(settings.colorMode == .solid ? 1 : 0).padding(-3) }
                .accessibilityLabel("取色")
            mode(.random, Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)))
                .accessibilityLabel("随机")
            mode(.rainbow, Circle().fill(LinearGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple], startPoint: .leading, endPoint: .trailing)))
                .accessibilityLabel("彩虹")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 190)
        .sensoryFeedback(.selection, trigger: settings.colorMode)
    }

    /// 取色器映射到 solidColor，选了就切到单色
    private var picked: Binding<Color> {
        Binding {
            let c = DanmakuSettings.unpack(settings.solidColor)
            return Color(.sRGB, red: c.0, green: c.1, blue: c.2)
        } set: {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor($0).getRed(&r, green: &g, blue: &b, alpha: &a)
            settings.solidColor = DanmakuSettings.pack(Double(r), Double(g), Double(b))
            settings.colorMode = .solid
        }
    }

    private func mode(_ m: DanmakuSettings.ColorMode, _ swatch: some View) -> some View {
        Button { settings.colorMode = m } label: {
            swatch.frame(width: 26, height: 26)
                .overlay { Circle().strokeBorder(.white, lineWidth: 2).opacity(settings.colorMode == m ? 1 : 0) }
                .overlay { Circle().strokeBorder(.primary.opacity(0.15), lineWidth: 1) }
                .padding(2)
        }
        .buttonStyle(.plain)
    }
}

/// 底下那条玻璃变成的输入框。发出去的弹幕落在按下发送的那一秒
struct DanmakuBar: View {
    var placeholder = "发条弹幕"
    /// 发出去；抛错时文字留着
    let send: (String) async throws -> Void
    let close: () -> Void
    @Environment(Router.self) private var router
    @State private var draft = Draft()
    @State private var showsEmoticons = false
    @State private var isSending = false

    private var words: String { draft.trimmed }

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                EmoticonField(draft: draft, placeholder: placeholder, maxLines: 3, submit: submit)
                    .padding(.leading, 20).padding(.vertical, 16)
                Button(showsEmoticons ? "键盘" : "表情", systemImage: showsEmoticons ? "keyboard" : "face.smiling") { toggle() }
                    .labelStyle(.iconOnly).font(.system(size: 20)).foregroundStyle(.white.opacity(0.7)).buttonStyle(.plain)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 46, height: 54).contentShape(.rect)
                Button(action: submit) {
                    Group { if isSending { ProgressView().tint(.black) } else { Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold)) } }
                        .foregroundStyle(.black)
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(words.isEmpty ? 0.35 : 1), in: .circle)
                        .frame(width: 50, height: 54).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(words.isEmpty || isSending)
                .accessibilityLabel("发送")
            }
            .foregroundStyle(.white)
            .frame(minHeight: 54)
            .glassEffect(.regular, in: .rect(cornerRadius: 27))
            if showsEmoticons {
                EmoticonGrid { draft.insert($0) } delete: { draft.deleteBackward() }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.28), value: showsEmoticons)
        .onAppear { draft.focus() }
        .onChange(of: draft.isFocused) { _, on in
            if on { showsEmoticons = false } else if !showsEmoticons, !isSending { close() }
        }
    }

    private func toggle() {
        if showsEmoticons { draft.focus() } else { showsEmoticons = true; draft.blur() }
    }

    private func submit() {
        let words = words
        guard !words.isEmpty, !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await send(words)
                close()
            } catch { router.handle(error); draft.focus() }
        }
    }
}
