//
//  GlanceChat.swift
//  Glance
//
//  The conversation shown in the notch, plus the rules for when the notch
//  is held open for it.
//

import Defaults
import SwiftUI

@MainActor
final class GlanceChat: ObservableObject {
    static let shared = GlanceChat()

    enum Phase: Equatable {
        case idle        // not holding the notch open
        case composing   // prompt field is active
        case streaming   // reply is arriving
        case done        // reply finished, still on screen
        case failed(ChatFailure)
    }

    @Published var messages: [ChatMessage] = []
    @Published var draft: String = ""
    @Published private(set) var phase: Phase = .idle
    /// Changing this asks the prompt field to take focus.
    @Published private(set) var focusRequest = UUID()

    /// How long a finished reply stays up after the user has clicked away.
    /// Attention detection will replace this fixed delay.
    private let lingerAfterClickAway: Duration = .seconds(6)

    private static let systemPrompt = """
        You are Glance, an assistant that answers inside the MacBook notch. \
        The answer area is small, so be concise: a few sentences unless the user asks for more. \
        Use plain text with light Markdown (bold, inline code, short lists).
        """

    private weak var viewModel: BoringViewModel?
    private var streamTask: Task<Void, Never>?
    private var lingerTask: Task<Void, Never>?
    private var dismissWhenFinished = false

    private init() {}

    /// True while the notch must not close on hover-out.
    var holdsNotchOpen: Bool { phase != .idle }

    var isStreaming: Bool { phase == .streaming }

    var lastPrompt: String? { messages.last(where: { $0.role == .user })?.content }

    var lastReply: String? {
        guard let last = messages.last, last.role == .assistant else { return nil }
        return last.content
    }

    // MARK: - Opening

    /// Called when the prompt opens (shortcut) or the prompt field is clicked.
    func beginComposing(in viewModel: BoringViewModel, requestFocus: Bool = true) {
        self.viewModel = viewModel
        lingerTask?.cancel()
        dismissWhenFinished = false
        if phase != .streaming {
            phase = .composing
        }
        if requestFocus {
            focusRequest = UUID()
        }
    }

    // MARK: - Sending

    func submit() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, phase != .streaming else { return }
        guard APIKeyStore.load() != nil else {
            phase = .failed(ChatFailure(kind: .missingKey))
            return
        }
        draft = ""
        send(prompt)
    }

    /// Sends the prompt that just failed again.
    func retry() {
        guard case .failed = phase else { return }
        if messages.last?.role == .assistant {
            messages.removeLast() // partial reply from a stream that broke
        }
        guard let last = messages.last, last.role == .user else { return }
        send(last.content)
    }

    private func send(_ prompt: String) {
        guard let apiKey = APIKeyStore.load() else {
            phase = .failed(ChatFailure(kind: .missingKey))
            return
        }
        // A prompt that never got an answer is replaced, not sent twice.
        if messages.last?.role == .user {
            messages.removeLast()
        }
        messages.append(ChatMessage(role: .user, content: prompt))
        let history = [ChatMessage(role: .system, content: Self.systemPrompt)] + messages
        messages.append(ChatMessage(role: .assistant, content: ""))
        phase = .streaming

        let model = Defaults[.openRouterModel]
        let client = OpenRouterClient(apiKey: apiKey, model: model)
        streamTask = Task { [weak self] in
            do {
                for try await piece in client.stream(messages: history) {
                    self?.appendToReply(piece)
                }
                self?.finish(error: nil, model: model)
            } catch {
                if !Task.isCancelled {
                    self?.finish(error: error, model: model)
                }
            }
        }
    }

    func stopStreaming() {
        guard phase == .streaming else { return }
        streamTask?.cancel()
        streamTask = nil
        dropEmptyReply()
        phase = .done
    }

    private func appendToReply(_ piece: String) {
        guard let index = messages.indices.last, messages[index].role == .assistant else { return }
        messages[index].content += piece
    }

    private func finish(error: Error?, model: String) {
        streamTask = nil
        if let error {
            dropEmptyReply()
            phase = .failed(ChatFailure(error, model: model))
        } else {
            phase = .done
        }
        if dismissWhenFinished {
            scheduleLinger()
        }
    }

    private func dropEmptyReply() {
        if let last = messages.last, last.role == .assistant, last.content.isEmpty {
            messages.removeLast()
        }
    }

    // MARK: - Closing

    /// The notch window lost keyboard focus, e.g. the user clicked another app.
    func windowResignedKey() {
        switch phase {
        case .idle:
            break
        case .streaming:
            dismissWhenFinished = true
        case .composing, .done, .failed:
            dismiss()
        }
    }

    /// Esc, the shortcut again, or clicking away: release the notch and close it.
    func dismiss() {
        streamTask?.cancel()
        streamTask = nil
        lingerTask?.cancel()
        dropEmptyReply()
        dismissWhenFinished = false
        phase = .idle
        if let viewModel, !viewModel.isMouseHovering() {
            viewModel.close()
        }
        NotificationCenter.default.post(name: .glanceDidDismiss, object: nil)
    }

    func newConversation() {
        streamTask?.cancel()
        streamTask = nil
        messages.removeAll()
        draft = ""
        phase = .composing
        focusRequest = UUID()
    }

    private func scheduleLinger() {
        lingerTask?.cancel()
        lingerTask = Task { [weak self, lingerAfterClickAway] in
            try? await Task.sleep(for: lingerAfterClickAway)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}
