//
//  ChatView.swift
//  Glance
//
//  Prompt field and streamed replies shown in the open notch. The notch is
//  sized to the latest exchange; earlier ones sit above it and can be
//  scrolled back to.
//

import Defaults
import SwiftUI

struct ChatView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var chat = GlanceChat.shared
    @ObservedObject var shelf = ShelfStateViewModel.shared
    @Default(.openRouterModel) private var model
    @FocusState private var promptFocused: Bool

    // Measured heights, used to size the notch to exactly what it shows.
    @State private var idleHeight: CGFloat = 0
    @State private var latestHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 34

    // Scroll position. The view follows the latest reply until the user scrolls up.
    @State private var viewportHeight: CGFloat = 0
    @State private var contentTop: CGFloat = 0
    @State private var contentBottom: CGFloat = 0
    @State private var followLatest = true
    @State private var scrollIntent = UserScrollTracker()

    private let spacing: CGFloat = 8
    private let exchangeSpacing: CGFloat = 16
    /// Faded strip at the top hinting at earlier exchanges above.
    private let fadeHeight: CGFloat = 14
    private let scrollSpace = "chatScroll"

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if chat.messages.isEmpty {
                idleHeader
                Spacer(minLength: 0)
            } else {
                conversation
            }
            promptArea
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
        // minHeight 0: take exactly the space offered, so content that doesn't fit yet
        // runs off the bottom instead of being pushed up under the menu bar.
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
        .onAppear {
            resizeNotch()
            scrollIntent.start()
        }
        .onDisappear { scrollIntent.stop() }
        .onChange(of: idleHeight) { resizeNotch() }
        .onChange(of: latestHeight) { resizeNotch() }
        .onChange(of: fieldHeight) { resizeNotch() }
        .onChange(of: chat.messages.isEmpty) { resizeNotch() }
        .animation(.smooth(duration: 0.25), value: chat.phase)
    }

    // MARK: - Idle

    @ViewBuilder
    private var idleHeader: some View {
        Group {
            if case .failed(let failure) = chat.phase {
                ErrorCard(failure: failure, onAction: perform)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(glanceGradient))
                        .shadow(color: .purple.opacity(0.45), radius: 6)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ask anything")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        HStack(spacing: 4) {
                            Keycap("⌥ Space")
                            Text("ask")
                            Keycap("⌘ E")
                                .padding(.leading, 4)
                            Text("see screen")
                            Keycap("esc")
                                .padding(.leading, 4)
                            Text("close")
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                    }

                    Spacer(minLength: 8)
                    ModelBadge(model: model)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { idleHeight = $0 }
    }

    // MARK: - Conversation

    private var conversation: some View {
        let exchanges = chat.exchanges
        return ScrollViewReader { proxy in
            ScrollView {
                // spacing 0: the end marker sits right under the latest reply, which the sizing relies on.
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: exchangeSpacing) {
                        ForEach(exchanges.dropLast()) { exchange in
                            exchangeView(exchange, isLatest: false)
                        }
                        if let latest = exchanges.last {
                            exchangeView(latest, isLatest: true)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { latestHeight = $0 }
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(scrollSpace)) } action: { frame in
                        contentMoved(to: frame, proxy: proxy)
                    }

                    Color.clear.frame(height: 1).id("end")
                }
            }
            .coordinateSpace(name: scrollSpace)
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.automatic)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                viewportHeight = height
                // The notch resizes from the bottom edge, which would leave the latest text out of view.
                if followLatest {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .mask(scrollFade)
            .overlay(alignment: .bottomTrailing) {
                if !followLatest && !isAtBottom {
                    jumpToLatestButton {
                        followLatest = true
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(.smooth(duration: 0.2), value: followLatest)
            .onAppear {
                followLatest = true
                proxy.scrollTo("end", anchor: .bottom)
            }
            .onChange(of: exchanges.count) {
                // A new prompt always brings the view back to the latest exchange.
                followLatest = true
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    /// Called whenever the conversation's frame changes inside the scroll view.
    /// Content also moves while the notch animates, so only a real scroll from the
    /// user (wheel or trackpad) decides whether to keep following the latest reply.
    private func contentMoved(to frame: CGRect, proxy: ScrollViewProxy) {
        contentTop = frame.minY
        contentBottom = frame.maxY
        if scrollIntent.isScrolling {
            followLatest = isAtBottom
        } else if followLatest {
            proxy.scrollTo("end", anchor: .bottom)
        }
    }

    private func exchangeView(_ exchange: GlanceChat.Exchange, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let thumbnail = chat.thumbnails[exchange.prompt.id] {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 30, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.2)))
                        .help("Screenshot sent with this prompt")
                } else if exchange.prompt.hadScreenshot {
                    Image(systemName: "eye")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(width: 22, height: 18)
                        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.07)))
                        .help("A screenshot was sent with this prompt (screenshots aren't saved)")
                }
                Text(exchange.prompt.content)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(isLatest ? 1 : 2)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.white.opacity(0.07)))
                    .layoutPriority(1)
                sentAttachments(exchange.prompt.attachments)
            }
            .frame(minHeight: 20)

            if let text = exchange.reply?.content, !text.isEmpty {
                Text(Self.markdown(text))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(isLatest ? 0.92 : 0.7))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isLatest && chat.isStreaming {
                TypingDots()
            }

            if isLatest, case .failed(let failure) = chat.phase {
                ErrorCard(failure: failure, onAction: perform)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Fades a thin strip at the top when there's earlier conversation above.
    /// The notch is sized with room for this strip, so it never covers the latest prompt.
    private var scrollFade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: contentTop < -1 ? fadeHeight : 0)
            Color.black
        }
    }

    private func jumpToLatestButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(0.16)))
                .overlay(Circle().strokeBorder(.white.opacity(0.2)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(4)
        .help("Jump to latest")
    }

    /// The bottom of the conversation is in view (within a few points).
    private var isAtBottom: Bool {
        viewportHeight == 0 || contentBottom <= viewportHeight + 24
    }


    /// Files sent with a prompt: the first two by name, then a count.
    @ViewBuilder
    private func sentAttachments(_ attachments: [ChatAttachment]) -> some View {
        if !attachments.isEmpty {
            HStack(spacing: 4) {
                ForEach(attachments.prefix(2)) { attachment in
                    HStack(spacing: 3) {
                        Image(systemName: attachment.symbol)
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(attachment.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .frame(maxWidth: 120)
                    .background(Capsule().fill(.white.opacity(0.05)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
                }
                if attachments.count > 2 {
                    Text("+\(attachments.count - 2)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .help(attachments.map(\.name).joined(separator: ", "))
        }
    }

    // MARK: - Prompt field

    /// Attachment chips (when there are any) and the prompt field. Measured together for sizing.
    private var promptArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !chat.pendingAttachments.isEmpty {
                attachmentChips
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            promptField
        }
        .animation(.smooth(duration: 0.2), value: chat.pendingAttachments.map(\.id))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
    }

    private var attachmentChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(chat.pendingAttachments) { attachment in
                    AttachmentChip(attachment: attachment) {
                        chat.removeAttachment(attachment.id)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.never)
        // A horizontal scroll view takes any height it's offered; pin it to the chips'
        // own height so the notch grows to fit them instead of squeezing the row.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var promptField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(glanceGradient)
                .symbolEffect(.pulse, isActive: chat.isStreaming)

            TextField(placeholder, text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .lineLimit(1...3)
                .focused($promptFocused)
                .onSubmit { chat.submit() }
                .onExitCommand { chat.dismiss() }

            attachMenu
            eyeToggle
            sendButton
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .glassCapsule()
        .overlay(Capsule().strokeBorder(.white.opacity(promptFocused ? 0.18 : 0.06)))
        .animation(.smooth(duration: 0.2), value: promptFocused)
        .task(id: chat.focusRequest) {
            // Only take focus when Glance was asked to prompt, not on a plain hover-open.
            guard chat.phase != .idle else { return }
            try? await Task.sleep(for: .milliseconds(60))
            promptFocused = true
        }
        .onChange(of: promptFocused) { _, focused in
            if focused {
                chat.beginComposing(in: vm, requestFocus: false)
            }
        }
    }

    /// Paperclip: tick shelf items to send with the next prompt.
    private var attachMenu: some View {
        let count = chat.pendingAttachments.count
        return Menu {
            if shelf.items.isEmpty {
                Text("The shelf is empty")
                Text("Drop files on the notch to add them")
            } else {
                Section("Send with the next prompt") {
                    ForEach(shelf.items) { item in
                        Toggle(isOn: Binding(
                            get: { chat.isAttached(item) },
                            set: { _ in chat.toggleAttachment(item) }
                        )) {
                            Text(item.displayName.isEmpty ? "Untitled" : String(item.displayName.prefix(50)))
                        }
                    }
                }
                if count > 0 {
                    Divider()
                    Button("Remove all") {
                        for attachment in chat.pendingAttachments {
                            chat.removeAttachment(attachment.id)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "paperclip")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(count > 0 ? AnyShapeStyle(glanceGradient) : AnyShapeStyle(.white.opacity(0.4)))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(.white.opacity(count > 0 ? 0.14 : 0)))
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(shelf.items.isEmpty ? "Attach shelf files (the shelf is empty)" : "Attach files from the shelf")
    }

    /// Attach a screenshot to the prompt (⌘E).
    private var eyeToggle: some View {
        let on = chat.attachScreen
        return Button {
            chat.toggleAttachScreen()
        } label: {
            Image(systemName: on ? "eye.fill" : "eye.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? AnyShapeStyle(glanceGradient) : AnyShapeStyle(.white.opacity(0.4)))
                .frame(width: 28, height: 22)
                .background(Capsule().fill(.white.opacity(on ? 0.14 : 0)))
                .overlay(Capsule().strokeBorder(.white.opacity(on ? 0.2 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("e", modifiers: .command)
        .animation(.smooth(duration: 0.2), value: on)
        .help(on ? "Your screen is attached to each prompt (⌘E to turn off)" : "Attach your screen to the prompt (⌘E)")
    }

    private var sendButton: some View {
        let active = canSend || chat.isStreaming
        return Button {
            if chat.isStreaming {
                chat.stopStreaming()
            } else {
                chat.submit()
            }
        } label: {
            Image(systemName: chat.isStreaming ? "stop.fill" : "arrow.up")
                .font(.system(size: chat.isStreaming ? 8 : 11, weight: .bold))
                .foregroundStyle(active ? .black : .white.opacity(0.35))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(active ? 1 : 0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!active)
        .animation(.smooth(duration: 0.15), value: active)
        .help(chat.isStreaming ? "Stop" : "Send")
    }

    private var placeholder: String {
        let files = chat.pendingAttachments.count
        if files > 0 {
            return chat.attachScreen ? "Ask about these and your screen…" : (files == 1 ? "Ask about this file…" : "Ask about these files…")
        }
        return chat.attachScreen ? "Ask about your screen…" : "Ask Glance…"
    }

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chat.isLoadingAttachments
    }

    // MARK: - Actions

    private func perform(_ action: ChatFailure.Action) {
        switch action {
        case .retry:
            chat.retry()
        case .openSettings:
            SettingsRouter.shared.tab = "Model"
            SettingsWindowController.shared.showWindow()
        case .openScreenSettings:
            ScreenCapture.openPrivacySettings()
        case .addCredits:
            if let url = URL(string: "https://openrouter.ai/settings/credits") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Sizing

    /// Sizes the notch to the latest exchange: it grows with the reply (in 10 pt
    /// steps, so streaming doesn't resize on every token) up to the maximum
    /// height, after which the reply scrolls. Earlier exchanges never add height.
    private func resizeNotch() {
        guard vm.notchState == .open else { return }
        let hasEarlier = chat.exchanges.count > 1
        // Idle: the Spacer under the header adds a second stack gap.
        let top = chat.messages.isEmpty ? idleHeight + spacing : latestHeight + 1 + (hasEarlier ? fadeHeight : 0)
        let needed = 4 + top + spacing + fieldHeight
        // Computed from fixed sizes, never from this view's own measured frame:
        // that frame animates with the notch and would feed back into the resize.
        var height = vm.notchChromeHeight + needed
        height = min((height / 10).rounded(.up) * 10, maxOpenNotchHeight)
        vm.homeOpenHeight = height
        sizingLog.debug("resize latest=\(latestHeight, privacy: .public) idle=\(idleHeight, privacy: .public) field=\(fieldHeight, privacy: .public) chrome=\(vm.notchChromeHeight, privacy: .public) target=\(height, privacy: .public) current=\(vm.notchSize.height, privacy: .public)")
        guard abs(height - vm.notchSize.height) >= 1 else { return }
        withAnimation(.smooth(duration: 0.25)) {
            vm.notchSize = CGSize(width: openNotchSize.width, height: height)
        }
    }

    private static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Notices scroll-wheel and trackpad scrolling in the notch, so the chat can tell
/// a user's scroll apart from content moving during an animation.
final class UserScrollTracker {
    private var monitor: Any?
    private var lastScroll = Date.distantPast

    /// True during, and briefly after, a scroll gesture (including momentum).
    var isScrolling: Bool { Date().timeIntervalSince(lastScroll) < 0.25 }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            if event.window is BoringNotchWindow {
                self?.lastScroll = Date()
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }

    deinit { stop() }
}
