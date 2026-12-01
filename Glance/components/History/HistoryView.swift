//
//  HistoryView.swift
//  Glance
//
//  The History tab: past conversations, newest first. Clicking one picks it
//  back up in the chat.
//

import Defaults
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var vm: BoringViewModel
    @ObservedObject var store = ConversationStore.shared
    @ObservedObject var chat = GlanceChat.shared
    @Default(.saveChatHistory) private var saveHistory
    @State private var hovered: UUID?

    var body: some View {
        Group {
            if store.conversations.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if !saveHistory {
                    Text("History is off. New chats aren't being saved.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange.opacity(0.8))
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                }
                ForEach(sections, id: \.title) { section in
                    Text(section.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.38))
                        .padding(.horizontal, 8)
                        .padding(.top, section.title == sections.first?.title ? 0 : 8)
                        .padding(.bottom, 3)
                    ForEach(section.items) { conversation in
                        row(conversation)
                    }
                }
            }
            .padding(.bottom, 6)
        }
        .scrollIndicators(.automatic)
    }

    private func row(_ conversation: SavedConversation) -> some View {
        let isHovered = hovered == conversation.id
        let isOpen = chat.conversationID == conversation.id && !chat.messages.isEmpty
        return HStack(spacing: 10) {
            Image(systemName: isOpen ? "bubble.left.fill" : "bubble.left")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOpen ? AnyShapeStyle(glanceGradient) : AnyShapeStyle(.white.opacity(0.4)))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                if !conversation.preview.isEmpty {
                    Text(conversation.preview)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if isHovered {
                Button {
                    withAnimation(.smooth(duration: 0.2)) {
                        store.delete(conversation.id)
                        chat.forgetConversation(conversation.id)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(.white.opacity(0.1)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Delete this conversation")
            } else {
                Text(timeLabel(conversation.updated))
                    .font(.system(size: 10.5, design: .rounded))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.white.opacity(isHovered ? 0.08 : (isOpen ? 0.05 : 0)))
        )
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { inside in
            hovered = inside ? conversation.id : (hovered == conversation.id ? nil : hovered)
        }
        .onTapGesture {
            chat.open(conversation, in: vm)
            withAnimation(.smooth) {
                BoringViewCoordinator.shared.currentView = .home
            }
        }
        .animation(.smooth(duration: 0.15), value: isHovered)
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: saveHistory ? "clock.arrow.circlepath" : "clock.badge.xmark")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(glanceGradient)
            Text(saveHistory ? "No conversations yet" : "History is off")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Text(saveHistory ? "Chats you have with Glance show up here." : "Turn on “Save chat history” in Settings → Model.")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Grouping

    private struct Section {
        let title: String
        var items: [SavedConversation]
    }

    private var sections: [Section] {
        let calendar = Calendar.current
        let now = Date()
        var result: [Section] = []
        for conversation in store.conversations {
            let title: String
            if calendar.isDateInToday(conversation.updated) {
                title = "Today"
            } else if calendar.isDateInYesterday(conversation.updated) {
                title = "Yesterday"
            } else if let days = calendar.dateComponents([.day], from: conversation.updated, to: now).day, days < 7 {
                title = "Previous 7 days"
            } else {
                title = "Earlier"
            }
            if result.last?.title == title {
                result[result.count - 1].items.append(conversation)
            } else {
                result.append(Section(title: title, items: [conversation]))
            }
        }
        return result
    }

    private func timeLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7, !calendar.isDateInYesterday(date) {
            return date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDateInYesterday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}
