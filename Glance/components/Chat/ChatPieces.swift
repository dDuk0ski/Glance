//
//  ChatPieces.swift
//  Glance
//
//  Small views used by the chat in the notch.
//

import SwiftUI

/// Accent gradient used for Glance's sparkle.
let glanceGradient = LinearGradient(
    colors: [Color(red: 0.45, green: 0.78, blue: 1.0), Color(red: 0.72, green: 0.55, blue: 1.0)],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
)

/// A failed request: what went wrong and the button most likely to fix it.
struct ErrorCard: View {
    let failure: ChatFailure
    let onAction: (ChatFailure.Action) -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: failure.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 32, height: 32)
            .shadow(color: tint.opacity(0.5), radius: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(failure.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(failure.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button(failure.actionTitle) { onAction(failure.action) }
                .buttonStyle(TintedCapsuleButtonStyle(tint: tint))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.3)))
    }

    private var tint: Color {
        switch failure.kind {
        case .missingKey, .badKey, .badModel, .screenAccess: .orange
        case .noCredits: .purple
        case .rateLimited: .yellow
        case .offline: .blue
        case .server, .other: Color(red: 1.0, green: 0.36, blue: 0.42)
        }
    }
}

struct TintedCapsuleButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.55 : 0.35)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
            .contentShape(Capsule())
    }
}

/// A shelf item waiting to go out with the next prompt. Greyed out, with the
/// reason on hover, when Glance can't send it.
struct AttachmentChip: View {
    let attachment: ChatAttachment
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        let problem = attachment.problem
        HStack(spacing: 5) {
            Group {
                if attachment.isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: problem == nil ? attachment.symbol : "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(problem == nil ? AnyShapeStyle(glanceGradient) : AnyShapeStyle(.orange.opacity(0.8)))
                }
            }
            .frame(width: 12, height: 12)

            Text(attachment.name)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(problem == nil ? 0.85 : 0.45))
                .strikethrough(problem != nil, color: .white.opacity(0.3))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 140, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.45))
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(.white.opacity(hovering ? 0.16 : 0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Don't send this")
        }
        .padding(.leading, 7)
        .padding(.trailing, 4)
        .padding(.vertical, 3)
        .background(Capsule().fill(.white.opacity(problem == nil ? 0.09 : 0.04)))
        .overlay(Capsule().strokeBorder(problem == nil ? Color.white.opacity(0.12) : Color.orange.opacity(0.3)))
        .onHover { hovering = $0 }
        .help(problem.map { "\($0). It won't be sent." } ?? attachment.name)
        .animation(.smooth(duration: 0.15), value: hovering)
    }
}

/// Three pulsing dots while the first words of a reply are on their way.
struct TypingDots: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(.white.opacity(0.75))
                    .frame(width: 5, height: 5)
                    .scaleEffect(animating ? 1 : 0.55)
                    .opacity(animating ? 1 : 0.35)
                    .animation(
                        .easeInOut(duration: 0.55).repeatForever().delay(Double(index) * 0.18),
                        value: animating
                    )
            }
        }
        .padding(.vertical, 6)
        .onAppear { animating = true }
    }
}

/// A key drawn like a keyboard key, for shortcut hints.
struct Keycap: View {
    let label: String

    init(_ label: String) { self.label = label }

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white.opacity(0.14)))
    }
}

/// The model's short name, e.g. "claude-haiku-5.5".
struct ModelBadge: View {
    let model: String

    var body: some View {
        Text(model.split(separator: "/").last.map(String.init) ?? model)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.4))
            .lineLimit(1)
    }
}

extension View {
    /// Liquid Glass on macOS 26+, a translucent capsule before that.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self
                .background(.white.opacity(0.08), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        }
    }
}
