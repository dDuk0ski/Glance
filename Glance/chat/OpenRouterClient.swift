//
//  OpenRouterClient.swift
//  Glance
//
//  Streams chat completions from OpenRouter (OpenAI-compatible API).
//

import Foundation

struct ChatMessage: Identifiable, Equatable {
    enum Role: String {
        case system, user, assistant
    }

    let id = UUID()
    let role: Role
    var content: String
    /// Screenshot sent with this message, if the eye toggle was on.
    var imageJPEG: Data? = nil
}

enum OpenRouterError: LocalizedError {
    case badResponse
    case http(status: Int, message: String)
    case api(String)

    var errorDescription: String? {
        switch self {
        case .badResponse:
            return "OpenRouter sent an unexpected response."
        case .http(let status, let message):
            return status == 401 ? "OpenRouter rejected the API key. Check it in Settings → Model." : "OpenRouter error \(status): \(message)"
        case .api(let message):
            return "OpenRouter error: \(message)"
        }
    }
}

struct OpenRouterClient {
    static let endpoint = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    let apiKey: String
    let model: String

    /// Yields the reply text piece by piece as it arrives.
    func stream(messages: [ChatMessage]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: makeRequest(messages))
                    guard let http = response as? HTTPURLResponse else { throw OpenRouterError.badResponse }

                    guard http.statusCode == 200 else {
                        var body = Data()
                        for try await byte in bytes { body.append(byte) }
                        throw OpenRouterError.http(
                            status: http.statusCode,
                            message: Self.errorMessage(in: body) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                        )
                    }

                    // Server-sent events: "data: {json}" lines, ": comment" keep-alives, "data: [DONE]" at the end.
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data) else { continue }
                        if let error = chunk.error { throw OpenRouterError.api(error.message) }
                        if let text = chunk.choices?.first?.delta?.content, !text.isEmpty {
                            continuation.yield(text)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func makeRequest(_ messages: [ChatMessage]) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Glance", forHTTPHeaderField: "X-Title")
        let body: [String: Any] = [
            "model": model,
            "stream": true,
            "messages": messages.map(Self.encode),
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Plain text, or an image followed by the text when a screenshot is attached.
    static func encode(_ message: ChatMessage) -> [String: Any] {
        guard let jpeg = message.imageJPEG else {
            return ["role": message.role.rawValue, "content": message.content]
        }
        return [
            "role": message.role.rawValue,
            "content": [
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]],
                ["type": "text", "text": message.content],
            ],
        ]
    }

    private static func errorMessage(in body: Data) -> String? {
        (try? JSONDecoder().decode(ErrorEnvelope.self, from: body))?.error?.message
    }

    private struct StreamChunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                let content: String?
            }
            let delta: Delta?
        }
        let choices: [Choice]?
        let error: APIError?
    }

    private struct APIError: Decodable {
        let message: String
    }

    private struct ErrorEnvelope: Decodable {
        let error: APIError?
    }
}
