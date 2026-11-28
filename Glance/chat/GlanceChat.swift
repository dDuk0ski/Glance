//
//  GlanceChat.swift
//  Glance
//
//  The conversation shown in the notch, plus the rules for when the notch
//  is held open for it.
//

import Defaults
import OSLog
import SwiftUI

let sizingLog = os.Logger(subsystem: "edu.csi4130.Glance", category: "sizing")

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
    /// Eye toggle: attach a screenshot of the screen to each prompt.
    @Published var attachScreen = Defaults[.attachScreen] {
        didSet { Defaults[.attachScreen] = attachScreen }
    }
    /// Small previews of attached screenshots, by user message ID.
    private(set) var thumbnails: [UUID: NSImage] = [:]

    /// One prompt and its reply.
    struct Exchange: Identifiable {
        let prompt: ChatMessage
        let reply: ChatMessage?
        var id: UUID { prompt.id }
    }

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

    var exchanges: [Exchange] {
        var result: [Exchange] = []
        for (index, message) in messages.enumerated() where message.role == .user {
            let next = messages.indices.contains(index + 1) ? messages[index + 1] : nil
            result.append(Exchange(prompt: message, reply: next?.role == .assistant ? next : nil))
        }
        return result
    }

    func toggleAttachScreen() {
        attachScreen.toggle()
        if attachScreen {
            ScreenCapture.requestPermission()
        }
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
        let userMessage = ChatMessage(role: .user, content: prompt)
        messages.append(userMessage)
        messages.append(ChatMessage(role: .assistant, content: ""))
        phase = .streaming

        let attach = attachScreen
        let screen = viewModel?.screenUUID.flatMap { NSScreen.screen(withUUID: $0) }
        let model = Defaults[.openRouterModel]
        let client = OpenRouterClient(apiKey: apiKey, model: model)
        streamTask = Task { [weak self] in
            do {
                if attach {
                    // Taken now, while the user's screen still shows what they're asking about.
                    let jpeg = try await ScreenCapture.captureJPEG(of: screen)
                    guard !Task.isCancelled else { return }
                    self?.attach(jpeg, to: userMessage.id)
                }
                guard let self else { return }
                // Everything except the empty reply placeholder.
                let history = [ChatMessage(role: .system, content: Self.systemPrompt)] + self.messages.dropLast()
                for try await piece in client.stream(messages: history) {
                    self.appendToReply(piece)
                }
                self.finish(error: nil, model: model)
            } catch {
                if !Task.isCancelled {
                    self?.finish(error: error, model: model)
                }
            }
        }
    }

    private func attach(_ jpeg: Data, to messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        thumbnails[messageID] = ScreenCapture.thumbnail(from: jpeg)
        messages[index].imageJPEG = jpeg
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
        thumbnails.removeAll()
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

    #if DEBUG
    /// Debug builds only: launch with -GlanceSelfTest to stream two fake replies
    /// (no network) and log how the notch sizes itself.
    func runSelfTest(in viewModel: BoringViewModel) async {
        beginComposing(in: viewModel, requestFocus: false)
        let script = [
            ("first question", String(repeating: "This is a streamed sentence that wraps across the notch. ", count: 6)),
            ("second question", String(repeating: "Another longer reply that should make the notch grow line by line. ", count: 10)),
        ]
        for (prompt, reply) in script {
            messages.append(ChatMessage(role: .user, content: prompt))
            messages.append(ChatMessage(role: .assistant, content: ""))
            phase = .streaming
            try? await Task.sleep(for: .milliseconds(500))
            for word in reply.split(separator: " ") {
                appendToReply(word + " ")
                try? await Task.sleep(for: .milliseconds(20))
            }
            phase = .done
            try? await Task.sleep(for: .seconds(1.5))
            sizingLog.notice("selftest checkpoint after \(prompt, privacy: .public)")
            try? await Task.sleep(for: .seconds(0.5))
        }
        dismiss()
    }
    #endif

}
