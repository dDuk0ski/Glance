//
//  ChatView.swift
//  Glance
//
//  Prompt field and streamed reply shown in the open notch.
//

import Defaults
import SwiftUI

struct ChatView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var chat = GlanceChat.shared
    @Default(.openRouterModel) private var model
    @FocusState private var promptFocused: Bool

    // Measured heights, used to size the notch to exactly what it shows.
    @State private var idleHeight: CGFloat = 0
    @State private var replyHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 34

    private let spacing: CGFloat = 8
    private let promptRowHeight: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let prompt = chat.lastPrompt {
                promptRow(prompt)
                reply
            } else {
                idleHeader
                Spacer(minLength: 0)
            }
            promptField
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
        // minHeight 0: take exactly the space offered, so content that doesn't fit yet
        // runs off the bottom instead of being pushed up under the menu bar.
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
        .onAppear { resizeNotch() }
        .onChange(of: idleHeight) { resizeNotch() }
        .onChange(of: replyHeight) { resizeNotch() }
        .onChange(of: fieldHeight) { resizeNotch() }
        .onChange(of: chat.lastPrompt) { resizeNotch() }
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

    private func promptRow(_ prompt: String) -> some View {
        HStack(spacing: 8) {
            Text(prompt)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Capsule().fill(.white.opacity(0.07)))
            Spacer(minLength: 8)
            ModelBadge(model: model)
            newChatButton
        }
        .frame(height: promptRowHeight)
    }

    private var reply: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let text = chat.lastReply, !text.isEmpty {
                        Text(Self.markdown(text))
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if chat.isStreaming {
                        TypingDots()
                    }

                    if case .failed(let failure) = chat.phase {
                        ErrorCard(failure: failure, onAction: perform)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }

                    Color.clear.frame(height: 1).id("end")
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { replyHeight = $0 }
            }
            .scrollIndicators(.never)
            .onChange(of: chat.lastReply) {
                if chat.isStreaming {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
        }
    }

    private var newChatButton: some View {
        Button {
            chat.newConversation()
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New conversation")
        .disabled(chat.isStreaming)
    }

    // MARK: - Prompt field

    private var promptField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(glanceGradient)
                .symbolEffect(.pulse, isActive: chat.isStreaming)

            TextField("Ask Glance…", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .lineLimit(1...3)
                .focused($promptFocused)
                .onSubmit { chat.submit() }
                .onExitCommand { chat.dismiss() }

            sendButton
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .glassCapsule()
        .overlay(Capsule().strokeBorder(.white.opacity(promptFocused ? 0.18 : 0.06)))
        .animation(.smooth(duration: 0.2), value: promptFocused)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldHeight = $0 }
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

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Actions

    private func perform(_ action: ChatFailure.Action) {
        switch action {
        case .retry:
            chat.retry()
        case .openSettings:
            SettingsRouter.shared.tab = "Model"
            SettingsWindowController.shared.showWindow()
        case .addCredits:
            if let url = URL(string: "https://openrouter.ai/settings/credits") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Sizing

    /// Sizes the notch to its content: the reply grows it (in 10 pt steps, so
    /// streaming doesn't resize on every token) until it reaches the maximum
    /// height, after which the reply scrolls.
    private func resizeNotch() {
        guard vm.notchState == .open else { return }
        let top = chat.lastPrompt != nil ? promptRowHeight + spacing + replyHeight : idleHeight
        let needed = 4 + top + spacing + fieldHeight
        // Computed from fixed sizes, never from this view's own measured frame:
        // that frame animates with the notch and would feed back into the resize.
        var height = vm.notchChromeHeight + needed
        height = min((height / 10).rounded(.up) * 10, maxOpenNotchHeight)
        vm.homeOpenHeight = height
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
