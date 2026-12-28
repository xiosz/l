// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 分享：可以选好几个最近聊过的人一起发，也可以一下发给上次那些人；或者拷贝链接、用系统分享
struct ShareSheet: View {
    let post: Post
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: [Conversation] = []
    @State private var note = ""
    /// 发给每个人走到哪一步了，空的是还没开始发
    @State private var steps: [String: Step] = [:]
    @State private var problem: String?
    @State private var isOpen = true
    /// 打开时的那份，发送途中不跟着变
    @State private var last = Inbox.shared.lastShared
    private enum Step { case waiting, sending, sent, failed }
    private var isSending: Bool { steps.values.contains { $0 == .waiting || $0 == .sending } }
    private var isDone: Bool { !steps.isEmpty && steps.values.allSatisfy { $0 == .sent } }
    @FocusState private var typing: Bool

    var body: some View {
        let people = Inbox.shared.conversations
        ScrollView {
            VStack(spacing: 22) {
                HStack(spacing: 12) {
                    Button { UIPasteboard.general.url = post.webURL; finish("链接已拷贝") } label: { pill("拷贝链接", "link") }
                    ShareLink(item: post.webURL) { pill("更多", "square.and.arrow.up") }
                }
                .buttonStyle(.plain)
                if client.session != .signedIn {
                    Button("登录后可发给好友") { router.showsLogin = true }.font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 24)
                } else if people.isEmpty {
                    Group { if Inbox.shared.hasLoaded { Text(Inbox.shared.error ?? "暂无最近联系人").foregroundStyle(.secondary) } else { ProgressView() } }.padding(.vertical, 24)
                } else {
                    if !last.isEmpty { again(last) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 16) {
                        ForEach(people.prefix(40)) { c in
                            Button { withAnimation(.snappy(duration: 0.22)) { problem = nil; if let i = index(c) { chosen.remove(at: i) } else { chosen.append(c) } } } label: { person(c) }.buttonStyle(.plain)
                                .accessibilityAddTraits(index(c) != nil ? .isSelected : [])
                        }
                    }
                    .allowsHitTesting(steps.isEmpty)
                }
            }
            .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom) {
            if !chosen.isEmpty { bar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.smooth(duration: 0.3), value: isSending)
        .animation(.smooth(duration: 0.3), value: problem)
        .sensoryFeedback(.success, trigger: isDone) { _, on in on }
        .sensoryFeedback(.error, trigger: problem) { _, p in p != nil }
        .onDisappear { isOpen = false }
        // 面板在侧栏下面，不用给它让地方
        .ignoresSafeArea(.container, edges: .horizontal)
        .presentationDetents([.medium, .fraction(0.98)])
        .presentationDragIndicator(.visible)
        // 压暗一点，不然隔着玻璃整块发灰
        .quietSheet(dim: 0.55)
        .environment(\.colorScheme, .dark)
        .hostsLogin()
        .task { await Inbox.shared.refresh(minInterval: 60) }
    }

    private func pill(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(.primary.opacity(0.1), in: .capsule).contentShape(.capsule)
    }

    /// 上次分享过的那些人，一下全发
    private func again(_ last: [Conversation]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: -14) {
                ForEach(last.prefix(3)) { c in Avatar(url: c.avatar, size: 40).padding(2).background(.page, in: .circle) }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("上次分享").font(.caption).foregroundStyle(.secondary)
                Text(Self.names(last)).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(last.count > 1 ? "一起发送" : "发送") { send(last) }
                .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule).foregroundStyle(.primary)
                .allowsHitTesting(steps.isEmpty)
        }
    }

    private func index(_ c: Conversation) -> Int? { chosen.firstIndex { $0.id == c.id } }

    /// 底下一条：先是留言和发送，发出去以后变成进度
    private var bar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6).transition(.opacity) }
            HStack(spacing: 8) {
                Group {
                    if steps.isEmpty {
                        TextField("给\(Self.names(chosen))留言", text: $note).focused($typing).submitLabel(.send).onSubmit { send(chosen) }
                    } else {
                        Text(isDone ? "已发送给\(Self.names(chosen))" : isSending ? "正在发送给\(Self.names(chosen))" : "\(steps.values.count { $0 == .failed }) 人发送失败")
                            .contentTransition(.opacity).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .lineLimit(1).padding(.horizontal, 16).frame(height: 44)
                .glassEffect(.regular, in: .capsule)
                Button { steps.isEmpty ? send(chosen) : retry() } label: {
                    ZStack {
                        if isSending { ProgressView().tint(.black) }
                        else if isDone { Image(systemName: "checkmark").fontWeight(.bold).transition(.scale.combined(with: .opacity)) }
                        else { Text(steps.isEmpty ? "发送" : "重试").fontWeight(.semibold) }
                    }
                    .foregroundStyle(.black).frame(minWidth: 40).frame(height: 30)
                }
                .buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(.white)
                .allowsHitTesting(!isSending && !isDone)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func person(_ c: Conversation) -> some View {
        let isOn = index(c) != nil, step = steps[c.id]
        return VStack(spacing: 6) {
            Avatar(url: c.avatar, size: 56)
                // 选中的套一圈白边，没选的照常亮着
                .overlay { if isOn { Circle().strokeBorder(.white, lineWidth: 2.5).padding(-4) } }
                .overlay { if step == .sending { Circle().fill(.black.opacity(0.45)); ProgressView().tint(.white) } }
                .overlay(alignment: .bottomTrailing) {
                    if isOn, step != .sending, step != .waiting {
                        Image(systemName: step == .failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill").font(.system(size: 20))
                            .symbolRenderingMode(.palette).foregroundStyle(step == .failed ? .white : .black, step == .failed ? Color.brand : .white)
                            .contentTransition(.symbolEffect(.replace)).transition(.scale.combined(with: .opacity))
                    }
                }
            Text(c.name).font(.caption).lineLimit(1).foregroundStyle(isOn ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }

    private static func names(_ list: [Conversation]) -> String {
        list.count > 1 ? "\(list[0].name)等 \(list.count) 人" : list.first?.name ?? ""
    }

    private func retry() {
        let failed = chosen.filter { steps[$0.id] == .failed }
        send(failed)
    }

    /// 面板留着，一个个打勾，全发完自己收起来。中途关掉也会接着发，发完在外面说一声
    private func send(_ list: [Conversation]) {
        guard Features.sendingEnabled else { router.say(Features.sendingNote); return }
        guard !list.isEmpty, !isSending else { return }
        typing = false
        let note = note, post = post, router = router
        withAnimation(.smooth(duration: 0.25)) {
            problem = nil
            for c in list where index(c) == nil { chosen.append(c) }
            chosen = chosen.filter { c in list.contains { $0.id == c.id } || steps[c.id] == .sent }
            for c in list { steps[c.id] = .waiting }
            steps[list[0].id] = .sending
        }
        Task {
            var left = list, bad: AweError?
            do {
                try await Inbox.shared.share(post, to: list, note: note) { c, error in
                    left.removeAll { $0.id == c.id }
                    if let error { bad = error }
                    withAnimation(.smooth(duration: 0.25)) {
                        steps[c.id] = error == nil ? .sent : .failed
                        if let next = left.first { steps[next.id] = .sending }
                    }
                }
            } catch { bad = error as? AweError ?? .failed(error.localizedDescription) }
            if let bad {
                if case .needsLogin = bad { withAnimation { steps = [:] }; router.showsLogin = true; return }
                if isOpen { withAnimation(.smooth(duration: 0.25)) { problem = bad.localizedDescription } } else { router.say(bad.localizedDescription) }
            } else if isOpen {
                try? await Task.sleep(for: .seconds(0.9))
                dismiss()
            } else { router.say("已发送给\(Self.names(list))") }
        }
    }

    private func finish(_ text: String) { dismiss(); router.say(text) }
}
