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
    /// Shelf items to send with the next prompt. Cleared once it's sent.
    @Published private(set) var pendingAttachments: [ChatAttachment] = []
    /// The saved conversation this chat is written to.
    private(set) var conversationID: UUID?

    /// One prompt and its reply.
    struct Exchange: Identifiable {
        let prompt: ChatMessage
        let reply: ChatMessage?
        var id: UUID { prompt.id }
    }

    /// How long a finished reply stays up after the user has clicked away, when
    /// attention detection is off or the camera can't be used.
    private let lingerAfterClickAway: Duration = .seconds(6)
    /// With attention detection on, the reply closes when the user looks away, or
    /// after this long at most (the model can miss a glance away).
    private let maxAttentionHold: Duration = .seconds(60)
    /// The camera is watching whether the user still looks at the reply.
    @Published private(set) var watchingAttention = false

    private static let systemPrompt = """
        You are Glance, an assistant that answers inside the MacBook notch. \
        The answer area is small, so be concise: a few sentences unless the user asks for more. \
        Use plain text with light Markdown (bold, inline code, short lists).
        """

    private weak var viewModel: BoringViewModel?
    private var streamTask: Task<Void, Never>?
    private var lingerTask: Task<Void, Never>?
    private var dismissWhenFinished = false
    /// The user looked away while the reply was still streaming: the notch closes
    /// right away and the reply finishes (and is saved) out of view.
    private var closeWhenFinished = false
    private var finishingOutOfView = false
    /// The user clicked another window while a reply was up.
    private var clickedAway = false

    private init() {}

    /// True while the notch must not close on hover-out.
    var holdsNotchOpen: Bool { phase != .idle && !finishingOutOfView }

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

    var isLoadingAttachments: Bool { pendingAttachments.contains(where: \.isLoading) }

    // MARK: - Attachments

    func isAttached(_ item: ShelfItem) -> Bool {
        pendingAttachments.contains { $0.id == item.id }
    }

    func toggleAttachment(_ item: ShelfItem) {
        if isAttached(item) {
            removeAttachment(item.id)
        } else {
            attach([item])
        }
    }

    func attach(_ items: [ShelfItem]) {
        for item in items where !isAttached(item) {
            let attachment = AttachmentLoader.attachment(for: item)
            pendingAttachments.append(attachment)
            guard attachment.isLoading else { continue }
            Task { [weak self] in
                let payload = await AttachmentLoader.load(item)
                guard let self, let index = self.pendingAttachments.firstIndex(where: { $0.id == item.id }) else { return }
                self.pendingAttachments[index].payload = payload
            }
        }
    }

    func removeAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// "Ask Glance" on shelf items: attach them and open the prompt.
    func askAbout(_ items: [ShelfItem]) {
        attach(items)
        NotificationCenter.default.post(name: .glanceOpenPrompt, object: nil)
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
        stopWatchingAttention()
        dismissWhenFinished = false
        closeWhenFinished = false
        finishingOutOfView = false
        clickedAway = false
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
        guard !prompt.isEmpty, phase != .streaming, !isLoadingAttachments else { return }
        guard APIKeyStore.load() != nil else {
            phase = .failed(ChatFailure(kind: .missingKey))
            return
        }
        draft = ""
        let attachments = pendingAttachments.filter(\.isSendable)
        pendingAttachments.removeAll()
        send(prompt, attachments: attachments)
    }

    /// Sends the prompt that just failed again.
    func retry() {
        guard case .failed = phase else { return }
        if messages.last?.role == .assistant {
            messages.removeLast() // partial reply from a stream that broke
        }
        guard let last = messages.last, last.role == .user else { return }
        send(last.content, attachments: last.attachments)
    }

    private func send(_ prompt: String, attachments: [ChatAttachment]) {
        guard let apiKey = APIKeyStore.load() else {
            phase = .failed(ChatFailure(kind: .missingKey))
            return
        }
        // A prompt that never got an answer is replaced, not sent twice.
        if messages.last?.role == .user {
            messages.removeLast()
        }
        let userMessage = ChatMessage(role: .user, content: prompt, attachments: attachments)
        messages.append(userMessage)
        messages.append(ChatMessage(role: .assistant, content: ""))
        phase = .streaming
        if Defaults[.attentionKeepsOpen] {
            watchAttention()
        }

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
        messages[index].hadScreenshot = true
    }

    func stopStreaming() {
        guard phase == .streaming else { return }
        streamTask?.cancel()
        streamTask = nil
        dropEmptyReply()
        phase = .done
        saveConversation()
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
        saveConversation()
        if closeWhenFinished {
            dismiss()
        } else if dismissWhenFinished {
            scheduleLinger()
        }
    }

    private func saveConversation() {
        guard Defaults[.saveChatHistory], !messages.isEmpty else { return }
        let id = conversationID ?? UUID()
        conversationID = id
        ConversationStore.shared.save(id: id, messages: messages, model: Defaults[.openRouterModel])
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
        case .streaming, .done:
            // A reply is on screen: keep it up while the user is still reading it.
            clickedAway = true
            if Defaults[.attentionKeepsOpen] {
                watchAttention()
                startHoldLimit()
            } else {
                lingerWithoutCamera()
            }
        case .composing, .failed:
            dismiss()
        }
    }

    /// The old fixed rule: a finished reply closes right away, a streaming one a few
    /// seconds after it finishes.
    private func lingerWithoutCamera() {
        if phase == .streaming {
            dismissWhenFinished = true
        } else {
            dismiss()
        }
    }

    /// Closes the reply once the user has looked away from it for a few seconds
    /// (the model's dismiss delay). Starts when a reply starts, so "ask, read,
    /// look away" closes it without a click.
    private func watchAttention(fresh: Bool = true) {
        guard fresh ? !watchingAttention : watchingAttention else { return }
        watchingAttention = true
        AttentionMonitor.shared.watch(
            fresh: fresh,
            onLookAway: { [weak self] in
                guard let self, self.watchingAttention else { return }
                if !self.draft.isEmpty, self.phase != .idle {
                    // Looking down to type a follow-up: keep the reply up.
                    self.watchAttention(fresh: false)
                    return
                }
                self.stopWatchingAttention()
                if self.phase == .streaming {
                    // Close now; the reply keeps streaming out of view and is saved.
                    self.closeWhenFinished = true
                    self.finishingOutOfView = true
                    self.viewModel?.close()
                } else {
                    self.dismiss()
                }
            },
            onUnavailable: { [weak self] in
                guard let self, self.watchingAttention else { return }
                self.watchingAttention = false
                // No camera: the old click-away rule applies, once the user clicks away.
                guard self.clickedAway else { return }
                self.lingerTask?.cancel()
                self.lingerWithoutCamera()
                if self.phase != .streaming, self.phase != .idle {
                    self.scheduleLinger()
                }
            }
        )
    }

    /// After a click away, the reply closes after `maxAttentionHold` at most, in
    /// case the model misses a look away.
    private func startHoldLimit() {
        guard watchingAttention else { return }
        lingerTask?.cancel()
        lingerTask = Task { [weak self, maxAttentionHold] in
            try? await Task.sleep(for: maxAttentionHold)
            guard !Task.isCancelled, let self, self.watchingAttention else { return }
            attentionLog.notice("closing after the maximum hold")
            self.dismiss()
        }
    }

    private func stopWatchingAttention() {
        guard watchingAttention else { return }
        watchingAttention = false
        AttentionMonitor.shared.unwatch()
    }

    /// Esc, the shortcut again, or clicking away: release the notch and close it.
    func dismiss() {
        streamTask?.cancel()
        streamTask = nil
        lingerTask?.cancel()
        stopWatchingAttention()
        dropEmptyReply()
        dismissWhenFinished = false
        closeWhenFinished = false
        finishingOutOfView = false
        clickedAway = false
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
        pendingAttachments.removeAll()
        conversationID = nil
        draft = ""
        phase = .composing
        focusRequest = UUID()
    }

    /// Picks up a saved conversation where it left off.
    func open(_ saved: SavedConversation, in viewModel: BoringViewModel) {
        streamTask?.cancel()
        streamTask = nil
        messages = saved.chatMessages
        thumbnails.removeAll()
        pendingAttachments.removeAll()
        conversationID = saved.id
        draft = ""
        beginComposing(in: viewModel)
        phase = .composing
    }

    /// A saved conversation was deleted; if it's the open one, later replies start a new entry.
    func forgetConversation(_ id: UUID? = nil) {
        if id == nil || id == conversationID {
            conversationID = nil
        }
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

    /// Debug builds only: launch with -GlanceUITour to show attachment chips, a sent
    /// exchange with attachments, then the History tab, a few seconds each. Nothing is
    /// sent or saved.
    func runUITour(in viewModel: BoringViewModel) async {
        beginComposing(in: viewModel, requestFocus: false)
        pendingAttachments = [
            ChatAttachment(id: UUID(), name: "lecture-07-notes.pdf", fileName: "lecture-07-notes.pdf", symbol: "doc.richtext", payload: .pdf(Data())),
            ChatAttachment(id: UUID(), name: "diagram.png", fileName: "diagram.png", symbol: "photo", payload: .image(jpeg: Data())),
            ChatAttachment(id: UUID(), name: "project.zip", fileName: "project.zip", symbol: "doc", payload: .unsupported("Can't read this file type")),
            ChatAttachment(id: UUID(), name: "big-dataset.csv", fileName: "big-dataset.csv", symbol: "doc.text", payload: nil),
        ]
        draft = "What do these cover?"
        try? await Task.sleep(for: .seconds(4))
        sizingLog.notice("uitour chips")
        let sent = Array(pendingAttachments.prefix(2))
        pendingAttachments.removeAll()
        draft = ""
        messages = [
            ChatMessage(role: .user, content: "What do these cover?", attachments: sent, hadScreenshot: true),
            ChatMessage(role: .assistant, content: "The notes cover **gradient descent** and the diagram shows the loss surface for a two-weight model."),
        ]
        phase = .done
        try? await Task.sleep(for: .seconds(4))
        sizingLog.notice("uitour exchange")
        BoringViewCoordinator.shared.currentView = .history
        try? await Task.sleep(for: .seconds(4))
        sizingLog.notice("uitour history")
        BoringViewCoordinator.shared.currentView = .home
        messages.removeAll()
        dismiss()
    }
    #endif

}
