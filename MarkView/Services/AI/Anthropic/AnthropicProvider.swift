import Foundation

final class AnthropicProvider: AIProvider {
    let providerType: AIProviderType = .anthropic
    private let apiVersion = "2023-06-01"

    func fetchModels(apiKey: String) async throws -> [AIModel] {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models")!)
        configure(&request, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)

        return try Self.decodeModels(data)
    }

    static func decodeModels(_ data: Data) throws -> [AIModel] {
        struct ModelsResponse: Decodable {
            struct Feature: Decodable { let supported: Bool? }
            struct Capabilities: Decodable { let image_input: Feature? }
            struct Item: Decodable { let id: String; let display_name: String?; let capabilities: Capabilities? }
            let data: [Item]
        }
        return try JSONDecoder().decode(ModelsResponse.self, from: data).data
            .map { AIModel(id: $0.id, displayName: $0.display_name ?? $0.id, provider: .anthropic,
                           acceptsImageInput: $0.capabilities?.image_input?.supported) }
            .filter { AIModelCatalog.isUsableTextModel($0.id) }
    }

    func testConnection(apiKey: String) async throws -> Bool {
        try await !fetchModels(apiKey: apiKey).isEmpty
    }

    func streamResponse(
        prompt: String,
        documentText: String,
        selectedText: String?,
        documentType: String,
        history: [AIMessage],
        images: [AIImageAttachment],
        blockListing: String?,
        model: AIModel,
        apiKey: String,
        maxOutputTokens: Int?,
        reasoningEffort: AIReasoningEffort?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard images.isEmpty || AIModelCatalog.supportsImages(model) else { throw AIProviderError.unsupportedImages(provider: providerType) }
                    var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
                    request.httpMethod = "POST"
                    configure(&request, apiKey: apiKey)

                    let messages = Self.messages(history: history, prompt: prompt, images: images)
                    request.httpBody = try JSONSerialization.data(withJSONObject: [
                        "model": model.id,
                        // The system prompt carries the whole document and is
                        // resent every turn; marking it cacheable lets follow-up
                        // questions about the same document read it from
                        // Anthropic's prompt cache at a fraction of the price.
                        "system": [[
                            "type": "text",
                            "text": AIPromptBuilder.systemInstruction(
                                documentText: documentText,
                                selectedText: selectedText,
                                documentType: documentType,
                                blockListing: blockListing
                            ),
                            "cache_control": ["type": "ephemeral"]
                        ]],
                        "messages": messages,
                        "max_tokens": min(maxOutputTokens ?? 16_384, 16_384),
                        "stream": true
                    ])

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    guard http.statusCode == 200 else {
                        var body = ""
                        for try await line in bytes.lines where body.count < 4_000 { body += line }
                        throw AIProviderError.httpStatus(
                            provider: providerType,
                            code: http.statusCode,
                            detail: AIProviderResponse.errorDetail(from: body)
                        )
                    }

                    var totals = AnthropicStreamUsage()
                    var yielded = false
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if totals.update(from: json) {
                            continuation.yield(.usage(AITokenUsage(inputTokens: totals.input, outputTokens: totals.output)))
                        }
                        guard json["type"] as? String == "content_block_delta",
                              let delta = json["delta"] as? [String: Any],
                              let text = delta["text"] as? String,
                              !text.isEmpty else { continue }
                        yielded = true
                        continuation.yield(.text(text))
                    }
                    guard yielded else { throw AIProviderError.emptyResponse(provider: providerType) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // Stop must reach the network: without this, cancelling the
            // consumer left the request streaming (and billing) to the end.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Only attach bytes explicitly included with this request. Historical
    /// turns keep their text and an omission marker across provider changes.
    static func messages(history: [AIMessage], prompt: String, images: [AIImageAttachment]) -> [[String: Any]] {
        var turns: [[String: Any]] = messages(history: history, prompt: prompt)
        guard !images.isEmpty else { return turns }
        let text = turns.last?["role"] as? String == "user" ? turns.removeLast()["content"] as? String : nil
        var parts: [[String: Any]] = images.map { image in
            ["type": "image", "source": ["type": "base64", "media_type": image.mimeType, "data": image.base64]]
        }
        if let text, !text.isEmpty { parts.append(["type": "text", "text": text]) }
        turns.append(["role": "user", "content": parts])
        return turns
    }

    static func messages(history: [AIMessage], prompt: String) -> [[String: String]] {
        var result: [[String: String]] = []
        func append(role: String, text: String) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if result.last?["role"] == role {
                result[result.count - 1]["content", default: ""] += "\n\n" + text
            } else if !result.isEmpty || role == "user" {
                result.append(["role": role, "content": text])
            }
        }
        for message in history.suffix(6) {
            let role = message.sender == .user ? "user" : "assistant"
            var content = message.content
            if message.sender == .user, !message.attachments.isEmpty {
                let note = "[Earlier image attachment omitted from text history.]"
                content = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? note : content + "\n" + note
            }
            append(role: role, text: content)
        }
        append(role: "user", text: prompt)
        return result
    }

    private func configure(_ request: inout URLRequest, apiKey: String) {
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    private func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw AIProviderError.httpStatus(
                provider: providerType,
                code: http.statusCode,
                detail: AIProviderResponse.errorDetail(from: data)
            )
        }
    }
}
