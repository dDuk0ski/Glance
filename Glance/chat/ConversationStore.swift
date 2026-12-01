//
//  ConversationStore.swift
//  Glance
//
//  Past conversations, one JSON file each in Application Support. Only text is
//  saved: screenshots and attached files are left out, with a note that they
//  were there.
//

import Foundation

struct SavedConversation: Codable, Identifiable, Equatable {
    struct Message: Codable, Equatable {
        let role: String
        let content: String
        var hadScreenshot = false
        var attachmentNames: [String] = []
    }

    let id: UUID
    var title: String
    let created: Date
    var updated: Date
    var model: String
    var messages: [Message]

    /// First line of the last reply, for the history list.
    var preview: String {
        let reply = messages.last(where: { $0.role == ChatMessage.Role.assistant.rawValue })?.content ?? ""
        return reply.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    var chatMessages: [ChatMessage] {
        messages.compactMap { saved in
            guard let role = ChatMessage.Role(rawValue: saved.role), role != .system else { return nil }
            let attachments = saved.attachmentNames.map {
                ChatAttachment(id: UUID(), name: $0, fileName: $0, symbol: "paperclip", payload: .notSaved)
            }
            return ChatMessage(role: role, content: saved.content, attachments: attachments, hadScreenshot: saved.hadScreenshot)
        }
    }

    static func title(for prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? prompt
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 60 ? String(trimmed.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" : trimmed
    }
}

@MainActor
final class ConversationStore: ObservableObject {
    static let shared = ConversationStore()

    /// Most recently updated first.
    @Published private(set) var conversations: [SavedConversation] = []

    private let directory: URL
    private let io = DispatchQueue(label: "edu.csi4130.Glance.history", qos: .utility)

    private init() {
        let fm = FileManager.default
        let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        directory = (support ?? fm.temporaryDirectory)
            .appendingPathComponent("Glance", isDirectory: true)
            .appendingPathComponent("Conversations", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let directory = directory
        Task.detached(priority: .utility) {
            let loaded = Self.readAll(in: directory)
            await MainActor.run { [weak self] in
                guard let self else { return }
                // Anything saved while loading wins over the copy on disk.
                let saved = Set(self.conversations.map(\.id))
                self.conversations = (self.conversations + loaded.filter { !saved.contains($0.id) })
                    .sorted { $0.updated > $1.updated }
            }
        }
    }

    /// Saves the chat under `id`, creating it the first time.
    func save(id: UUID, messages: [ChatMessage], model: String) {
        let kept = messages.compactMap { message -> SavedConversation.Message? in
            guard message.role != .system, !(message.role == .assistant && message.content.isEmpty) else { return nil }
            return SavedConversation.Message(
                role: message.role.rawValue,
                content: message.content,
                hadScreenshot: message.hadScreenshot || message.imageJPEG != nil,
                attachmentNames: message.attachments.map(\.name)
            )
        }
        guard let firstPrompt = kept.first(where: { $0.role == ChatMessage.Role.user.rawValue }) else { return }

        let now = Date()
        var conversation = conversations.first(where: { $0.id == id })
            ?? SavedConversation(id: id, title: SavedConversation.title(for: firstPrompt.content), created: now, updated: now, model: model, messages: [])
        conversation.messages = kept
        conversation.updated = now
        conversation.model = model

        conversations.removeAll { $0.id == id }
        conversations.insert(conversation, at: 0)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(conversation) else { return }
        let file = fileURL(for: id)
        io.async {
            try? data.write(to: file, options: .atomic)
        }
    }

    func delete(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        let file = fileURL(for: id)
        io.async {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func deleteAll() {
        let files = conversations.map { fileURL(for: $0.id) }
        conversations.removeAll()
        let directory = directory
        io.async {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
            // Also anything that hadn't finished loading.
            let leftovers = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for file in leftovers where file.pathExtension == "json" {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func fileURL(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    nonisolated private static func readAll(in directory: URL) -> [SavedConversation] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(SavedConversation.self, from: Data(contentsOf: $0)) }
    }
}
