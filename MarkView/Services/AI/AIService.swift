import Foundation
import SwiftUI

@MainActor
final class AIService: ObservableObject {
    @Published var activeProviderType: AIProviderType = .gemini {
        didSet {
            guard oldValue != activeProviderType else { return }
            UserDefaults.standard.set(activeProviderType.rawValue, forKey: "selectedAIProvider")
            Task { await refreshModels() }
        }
    }

    @Published var availableModels: [AIModel] = []
    @Published private(set) var modelsByProvider: [AIProviderType: [AIModel]] = [:]
    @Published var selectedModel: AIModel? {
        didSet {
            if let model = selectedModel {
                UserDefaults.standard.set(model.id, forKey: "selectedAIModel_\(model.provider.rawValue)")
            }
        }
    }

    @Published var conversation: [AIMessage] = [] {
        didSet { persistConversation() }
    }
    @Published var currentState: AIRequestState = .idle
    @Published var activeProposal: AIEditProposal?
    @Published private var modelPreferenceRevision = 0
    let tokenUsageStore: AITokenUsageStore
    private let providerOverrides: [AIProviderType: AIProvider]
    // SwiftUI queries these flags while typing and streaming. Only cache
    // availability. Every actual request still loads its key from Keychain.
    private var keyPresence: [AIProviderType: Bool] = [:]
    private var refreshGeneration = 0
    private let credential: (AIProviderType) -> String

    /// Where the conversations live between launches. Injectable so a test can
    /// point it at a scratch folder instead of the user's real history.
    let sessions: ChatSessionStore
    /// The chat currently on screen. A fresh one until something is said in it,
    /// at which point it earns a row in the history.
    @Published private(set) var currentSessionID = UUID()
    // The service belongs to one DocumentView, across all chats in that window.
    private let untitledDocumentID = UUID().uuidString

    func documentID(for url: URL?) -> String {
        guard let url else { return untitledDocumentID }
        return DocumentSafetyService.computeHash(text: url.standardizedFileURL.path)
    }

    func owns(_ proposal: AIEditProposal, fileURL: URL?) -> Bool {
        guard let origin = proposal.sourceDocumentID else { return false }
        return origin == untitledDocumentID || origin == documentID(for: fileURL)
    }

    private var currentSessionCreatedAt = Date()
    private var currentSessionTitle = ChatSession.untitled

    // MARK: - Conversations

    /// Puts the current chat away and starts an empty one.
    func startNewChat() {
        persistConversation()
        resetChat()
    }

    private func resetChat() {
        invalidateRequest()
        currentSessionID = UUID()
        currentSessionCreatedAt = Date()
        currentSessionTitle = ChatSession.untitled
        activeProposal = nil
        currentState = .idle
        conversation = []
    }

    /// Reopens a chat from the history.
    func openChat(_ id: UUID) {
        guard id != currentSessionID, let session = sessions.load(id) else { return }
        persistConversation()
        invalidateRequest()
        currentSessionID = session.id
        currentSessionCreatedAt = session.createdAt
        currentSessionTitle = session.title
        activeProposal = nil
        currentState = .idle

        // Reading a chat is not a change to it. Without this it would be
        // written straight back with a fresh timestamp and jump to the top of
        // the history just for having been opened.
        isRestoring = true
        conversation = session.messages
        isRestoring = false
    }

    /// Deletes a chat, and clears the screen if it was the one being shown.
    @discardableResult
    func deleteChat(_ id: UUID) -> Int {
        let freed = sessions.delete(id)
        if id == currentSessionID {
            resetChat()
        }
        return freed
    }

    @discardableResult
    func deleteAllChats() -> Int {
        let freed = sessions.deleteAll()
        resetChat()
        return freed
    }

    /// Writes the visible conversation to disk.
    ///
    /// Driven off `conversation`'s own `didSet` so every path that adds a
    /// message — a reply, a streamed chunk landing, an edit proposal — is
    /// covered without each having to remember to save.
    private func persistConversation() {
        // An empty conversation is a chat that has not happened yet; clearing
        // the screen is handled by whoever cleared it.
        guard !isRestoring, !conversation.isEmpty else { return }
        sessions.save(ChatSession(
            id: currentSessionID,
            title: currentSessionTitle,
            createdAt: currentSessionCreatedAt,
            updatedAt: Date(),
            messages: conversation
        ))
    }

    /// Set while a stored chat is being put back on screen, so restoring does
    /// not immediately write what it just read.
    private var isRestoring = false

    private var activeTask: Task<Void, Never>?
    /// A superseded request must not write state or transcript entries for the
    /// request that replaced it — cancellation only unblocks the old stream, it
    /// doesn't stop its continuation from running.
    private var requestGeneration = 0
    private var modelPreferenceObserver: NSObjectProtocol?

    private let geminiProvider = GeminiProvider()
    private let openAIProvider = OpenAIProvider()
    private let anthropicProvider = AnthropicProvider()
    private let mockProvider = MockAIProvider()

    private lazy var compatibleProviders: [AIProviderType: AIProvider] = [
        .openRouter: OpenAICompatibleProvider(
            providerType: .openRouter,
            baseURL: URL(string: "https://openrouter.ai/api/v1")!,
            extraHeaders: ["X-OpenRouter-Title": "Markowski"]
        ),
        .mistral: OpenAICompatibleProvider(
            providerType: .mistral,
            baseURL: URL(string: "https://api.mistral.ai/v1")!
        ),
        .groq: OpenAICompatibleProvider(
            providerType: .groq,
            baseURL: URL(string: "https://api.groq.com/openai/v1")!
        ),
        .xAI: OpenAICompatibleProvider(
            providerType: .xAI,
            baseURL: URL(string: "https://api.x.ai/v1")!
        ),
        .deepSeek: OpenAICompatibleProvider(
            providerType: .deepSeek,
            baseURL: URL(string: "https://api.deepseek.com/v1")!
        )
    ]

    /// `nil` rather than `.shared` as the default: a default argument is
    /// evaluated outside the initialiser's isolation, and reaching for a
    /// main-actor singleton from there is an error under Swift 6.
    init(sessions: ChatSessionStore? = nil, tokenUsage: AITokenUsageStore? = nil,
         providers: [AIProviderType: AIProvider] = [:],
         credential: @escaping (AIProviderType) -> String = { KeychainService.shared.getKey(forAccount: $0.keychainAccount) ?? "" }) {
        self.tokenUsageStore = tokenUsage ?? .shared
        self.providerOverrides = providers
        self.credential = credential
        self.sessions = sessions ?? .shared

        if let savedProvider = UserDefaults.standard.string(forKey: "selectedAIProvider"),
           let provider = AIProviderType(rawValue: savedProvider),
           provider != .mock {
            activeProviderType = provider
        }

        modelPreferenceObserver = NotificationCenter.default.addObserver(
            forName: AIModelPreferences.didChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let credentialsChanged = note.object is AIProviderType
            Task { @MainActor in
                if credentialsChanged {
                    await self?.refreshModels()
                    return
                }
                self?.modelPreferenceRevision += 1
                self?.repairSelectedModelAfterPreferenceChange()
            }
        }

        Task { await refreshModels() }
    }

    var activeProvider: AIProvider {
        provider(for: activeProviderType)
    }

    var modelPickerModels: [AIModel] {
        _ = modelPreferenceRevision
        return configuredProviderTypes
            .filter { hasKey(for: $0) }
            .flatMap { provider -> [AIModel] in
                let enabled = AIModelPreferences.enabledIDs(for: provider)
                return (modelsByProvider[provider] ?? []).filter { enabled.contains($0.id) }
            }
    }

    private func provider(for type: AIProviderType) -> AIProvider {
        if let override = providerOverrides[type] { return override }
        switch type {
        case .gemini: return geminiProvider
        case .openAI: return openAIProvider
        case .anthropic: return anthropicProvider
        case .openRouter, .mistral, .groq, .xAI, .deepSeek:
            return compatibleProviders[type]!
        case .mock: return mockProvider
        }
    }

    private func apiKey(for type: AIProviderType) -> String {
        let key = credential(type)
        keyPresence[type] = !key.isEmpty
        return key
    }

    private func hasKey(for type: AIProviderType) -> Bool {
        keyPresence[type] ?? !apiKey(for: type).isEmpty
    }

    var configuredProviderTypes: [AIProviderType] {
        AIProviderType.allCases.filter { provider in
            // MockAIProvider remains available to unit tests, but its
            // development-only models are never exposed in the user picker.
            guard provider != .mock else { return false }

            if provider == activeProviderType {
                return true
            }

            return hasKey(for: provider)
        }
    }

    /// The provider a request would actually use. The picker lists every
    /// configured provider in one flat list, so the selected model — not the
    /// last provider toggled — decides where the request goes.
    var requestProviderType: AIProviderType {
        selectedModel?.provider ?? activeProviderType
    }

    /// Non-nil when the provider a request would use has no key yet.
    var missingKeyProvider: AIProviderType? {
        let type = requestProviderType
        guard type != .mock, !hasKey(for: type) else { return nil }
        return type
    }

    func selectModel(_ model: AIModel) {
        if activeProviderType != model.provider {
            activeProviderType = model.provider
        }
        selectedModel = model
    }

    private func repairSelectedModelAfterPreferenceChange() {
        guard let selectedModel, !AIModelPreferences.isEnabled(selectedModel) else { return }
        self.selectedModel = modelPickerModels.first
        if let replacement = self.selectedModel {
            activeProviderType = replacement.provider
        }
    }

    var isRequestInFlight: Bool {
        switch currentState {
        case .preparing, .thinking, .streaming, .validating, .applying:
            return true
        case .idle, .proposedEdit, .failed, .cancelled:
            return false
        }
    }

    var streamingPreview: String {
        guard case .streaming(let rawText) = currentState else { return "" }
        return Self.extractPartialContent(from: rawText)
    }

    /// Show progress until validation, even when the model writes the summary first.
    var streamingProgressNote: String? {
        guard case .streaming(let rawText) = currentState else { return nil }
        guard rawText.contains("\"document_operations\"") || rawText.contains("\"document_edit\"") else { return nil }
        return "Preparing proposed changes…"
    }

    func refreshModels() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        keyPresence.removeAll()
        var refreshedModels: [AIProviderType: [AIModel]] = [:]

        for providerType in AIProviderType.allCases where providerType != .mock {
            guard generation == refreshGeneration else { return }
            let key = apiKey(for: providerType)
            guard providerType == .mock || !key.isEmpty else { continue }

            do {
                let models = try await provider(for: providerType).fetchModels(apiKey: key)
                AIModelPreferences.installDefaultsIfNeeded(for: providerType, models: models)
                refreshedModels[providerType] = models
            } catch {
                refreshedModels[providerType] = []
            }
        }

        guard generation == refreshGeneration else { return }
        modelsByProvider = refreshedModels
        availableModels = refreshedModels[activeProviderType] ?? []

        // A refresh must not silently move the user off the model they picked.
        let allModels = refreshedModels.values.flatMap { $0 }
        if let current = selectedModel,
           let refreshed = allModels.first(where: { $0.id == current.id && $0.provider == current.provider }) {
            if current != refreshed { selectedModel = refreshed }
            return
        }

        let savedId = UserDefaults.standard.string(forKey: "selectedAIModel_\(activeProviderType.rawValue)")
        selectedModel = availableModels.first(where: { $0.id == savedId })
            ?? availableModels.first
            ?? allModels.first
    }

    @discardableResult
    func sendMessage(
        prompt: String,
        documentText: String,
        selectedText: String?,
        documentType: String,
        fileURL: URL?,
        images: [AIImageAttachment] = [],
        selectionOnly: Bool = false,
        editorSelection: Bool = false
    ) -> Task<Void, Never>? {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        // An image on its own is a complete request — "what is this?" is
        // implied — so only reject a prompt that is empty in every way.
        guard !trimmedPrompt.isEmpty || !images.isEmpty else { return nil }

        invalidateRequest()
        let generation = requestGeneration
        let transmittedText: String
        let selectedRange: Range<Int>?
        if selectionOnly {
            guard images.isEmpty, let selectedText, !selectedText.isEmpty else {
                currentState = .failed("Select a document passage and remove attachments to send only the selection.")
                return nil
            }
            let bytes = Data(documentText.utf8)
            let range: Range<Int>?
            if editorSelection {
                range = AIMarkdownSnapshot(documentText).editorRange(for: selectedText, selectionOnly: true)
            } else {
                range = bytes.uniqueRange(of: Data(selectedText.utf8))
            }
            guard let range else {
                currentState = .failed(AIOperationError.selectionNotUnique.localizedDescription)
                return nil
            }
            selectedRange = range
            transmittedText = String(decoding: bytes[range], as: UTF8.self)
        } else {
            selectedRange = nil
            transmittedText = documentText
        }
        if !images.isEmpty, selectedModel.map(AIModelCatalog.supportsImages) != true {
            currentState = .failed("Choose a model with image input before sending these attachments.")
            return nil
        }
        conversation.append(AIMessage(sender: .user, content: trimmedPrompt, attachments: images))

        // Literal location questions are deterministic local work. Resolve
        // them from the in-memory document index before sending a whole file
        // to a provider. An attached image always needs the model.
        if !selectionOnly, images.isEmpty, let reference = localReference(for: trimmedPrompt, in: documentText) {
            let answer = "It appears under **\(reference.title)**."
            conversation.append(AIMessage(
                sender: .assistant,
                content: answer,
                documentLocation: reference.location,
                blocks: [
                    .markdown(answer),
                    .documentReference(reference)
                ]
            ))
            currentState = .idle
            return nil
        }

        guard let model = selectedModel else {
            currentState = .failed("No AI model is connected yet. Open AI Settings to continue.")
            return nil
        }

        // Route by the selected model's own provider. Using the last-toggled
        // provider instead sent Gemini requests with an OpenAI key whenever the
        // combined picker crossed providers.
        let providerType = model.provider
        let key = apiKey(for: providerType)
        if providerType != .mock && key.isEmpty {
            currentState = .failed("\(providerType.shortDisplayName) needs an API key before it can answer. Add one in AI Settings.")
            return nil
        }
        if activeProviderType != providerType {
            activeProviderType = providerType
        }
        let requestProvider = provider(for: providerType)

        let history = selectionOnly ? [] : Array(conversation.dropLast())
        let estimatedInput = AITokenEstimator.inputTokens(
            prompt: trimmedPrompt,
            documentText: transmittedText,
            selectedText: selectedText,
            history: history,
            images: images
        )
        let remainingTokens = tokenUsageStore.remainingTokens(for: model)
        if let remainingTokens, remainingTokens <= estimatedInput {
            currentState = .failed(AITokenLimitError.exhausted(
                modelName: model.displayName,
                limit: tokenUsageStore.policy(for: model).tokenLimit ?? remainingTokens
            ).localizedDescription)
            return nil
        }
        let maxOutputTokens = remainingTokens.map { max(1, $0 - estimatedInput) }
        let sourceDocumentID = documentID(for: fileURL)
        // Images with no question still need *a* question: an empty text part
        // is rejected by OpenAI, and asking nothing gets an unhelpful answer.
        let outgoingPrompt = trimmedPrompt.isEmpty
            ? "Describe what you see in the attached image, and relate it to this document where relevant."
            : trimmedPrompt
        currentState = .preparing

        activeTask = Task { [weak self] in
            let (snapshot, handles, listing, hash) = await Task.detached(priority: .userInitiated) {
                let snapshot = AIMarkdownSnapshot(transmittedText)
                let handles = AIBlockHandles(document: snapshot.document)
                let listing = AIDocumentOperations.promptListing(for: snapshot.document, handles: handles)
                return (snapshot, handles, listing, DocumentSafetyService.computeHash(text: documentText))
            }.value
            guard let self, !Task.isCancelled, self.requestGeneration == generation else { return }
            let request = PendingRequest(
                provider: requestProvider,
                model: model,
                apiKey: key,
                prompt: outgoingPrompt,
                documentText: transmittedText,
                selectedText: selectedText,
                documentType: documentType,
                history: history,
                images: images,
                blockListing: listing,
                maxOutputTokens: maxOutputTokens,
                estimatedInput: estimatedInput,
                originalHash: hash,
                sourceDocumentID: sourceDocumentID,
                snapshot: snapshot,
                originalDocument: documentText,
                selectedRange: selectedRange,
                editorSelection: editorSelection,
                handles: handles,
                repairAttempt: 0
            )
            await self.run(request, generation: generation)
        }
        return activeTask
    }

    /// Everything needed to send — or re-send — one request.
    private struct PendingRequest {
        let provider: AIProvider
        let model: AIModel
        let apiKey: String
        let prompt: String
        let documentText: String
        let selectedText: String?
        let documentType: String
        let history: [AIMessage]
        let images: [AIImageAttachment]
        let blockListing: String
        let maxOutputTokens: Int?
        let estimatedInput: Int
        let originalHash: String
        let sourceDocumentID: String
        let snapshot: AIMarkdownSnapshot
        let originalDocument: String
        let selectedRange: Range<Int>?
        let editorSelection: Bool
        let handles: AIBlockHandles
        /// How many times this request has been sent back to the model to fix
        /// operations that failed validation.
        let repairAttempt: Int
    }

    /// Operations that fail validation (an invented handle, a missing field, a
    /// header-row delete) are sent back once with the exact error, which a
    /// model nearly always fixes — instead of ending the turn on an error the
    /// user can do nothing about.
    private static let maximumRepairAttempts = 1

    private func run(_ request: PendingRequest, generation: Int) async {
        guard requestGeneration == generation, !Task.isCancelled else { return }

        var accumulatedResponse = ""
        var reportedUsage: AITokenUsage?

        // Every exit records what the request cost — a stopped, failed or
        // superseded request still spent the tokens it generated, and
        // leaving those off the ledger let a capped model run past its cap.
        var usageRecorded = false
        @MainActor func recordUsage() {
            guard !usageRecorded else { return }
            usageRecorded = true
            guard reportedUsage != nil || !accumulatedResponse.isEmpty else { return }
            self.tokenUsageStore.record(reportedUsage ?? AITokenUsage(
                inputTokens: request.estimatedInput,
                outputTokens: max(1, accumulatedResponse.count / 4),
                isEstimated: true
            ), for: request.model)
        }
        defer { recordUsage() }

        do {
            guard self.requestGeneration == generation else { return }
            self.currentState = .thinking
            let stream = request.provider.streamResponse(
                prompt: request.prompt,
                documentText: request.documentText,
                selectedText: request.selectedText,
                documentType: request.documentType,
                history: request.history,
                images: request.images,
                blockListing: request.blockListing,
                model: request.model,
                apiKey: request.apiKey,
                maxOutputTokens: request.maxOutputTokens,
                reasoningEffort: self.tokenUsageStore.policy(for: request.model).reasoningEffort
            )

            var lastPublishedAt = Date.distantPast

            for try await event in stream {
                guard self.requestGeneration == generation else { return }
                if Task.isCancelled {
                    self.commitPartialResponse(accumulatedResponse, state: .cancelled)
                    return
                }

                switch event {
                case .text(let chunk):
                    accumulatedResponse += chunk
                case .usage(let usage):
                    reportedUsage = usage
                    continue
                }
                let shouldPublish = Date().timeIntervalSince(lastPublishedAt) > 0.045
                    || accumulatedResponse.utf8.count < 80
                if shouldPublish {
                    self.currentState = .streaming(text: accumulatedResponse)
                    lastPublishedAt = Date()
                }
            }

            guard self.requestGeneration == generation else { return }
            guard !Task.isCancelled else {
                self.commitPartialResponse(accumulatedResponse, state: .cancelled)
                return
            }

            recordUsage()

            self.currentState = .validating
            if let failure = self.parseAndCommitResponse(
                rawResponse: accumulatedResponse,
                originalDocument: request.originalDocument,
                originalHash: request.originalHash,
                selectedText: request.selectedText,
                sourceDocumentID: request.sourceDocumentID,
                snapshot: request.snapshot,
                selectedRange: request.selectedRange,
                editorSelection: request.editorSelection,
                handles: request.handles,
                canRepair: request.repairAttempt < Self.maximumRepairAttempts
            ) {
                if let retry = self.repair(request, response: accumulatedResponse, error: failure) {
                    await self.run(retry, generation: generation)
                }
            }
        } catch is CancellationError {
            guard self.requestGeneration == generation else { return }
            self.commitPartialResponse(accumulatedResponse, state: .cancelled)
        } catch {
            guard self.requestGeneration == generation else { return }
            self.commitPartialResponse(accumulatedResponse, state: .failed(self.userFacingError(for: error)))
        }
    }

    /// The same request again, with the model's failed answer and the reason
    /// it was refused added to the conversation it sees.
    private func repair(_ request: PendingRequest, response: String, error: String) -> PendingRequest? {
        let retryPrompt = "Your previous document_operations failed validation: " + error
            + "\nReturn corrected JSON for the original request, using only the listed handles."
        // Some adapters strip historical images. Keep this turn's images
        // on the repair request itself and send each exactly once.
        let retryHistory = request.history + [
            AIMessage(sender: .user, content: request.prompt),
            AIMessage(sender: .assistant, content: response)
        ]
        let estimate = AITokenEstimator.inputTokens(prompt: retryPrompt, documentText: request.blockListing,
            selectedText: request.selectedText, history: retryHistory, images: retryHistory.suffix(6).flatMap(\.attachments) + request.images)
        let remaining = tokenUsageStore.remainingTokens(for: request.model)
        if let remaining, remaining <= estimate {
            currentState = .failed("The proposed change needs a correction, but this model has reached its token limit.")
            return nil
        }
        return PendingRequest(
            provider: request.provider,
            model: request.model,
            apiKey: request.apiKey,
            prompt: retryPrompt,
            documentText: request.documentText,
            selectedText: request.selectedText,
            documentType: request.documentType,
            history: retryHistory,
            images: request.images,
            blockListing: request.blockListing,
            maxOutputTokens: remaining.map { $0 - estimate },
            estimatedInput: estimate,
            originalHash: request.originalHash,
            sourceDocumentID: request.sourceDocumentID,
            snapshot: request.snapshot,
            originalDocument: request.originalDocument,
            selectedRange: request.selectedRange,
            editorSelection: request.editorSelection,
            handles: request.handles,
            repairAttempt: request.repairAttempt + 1
        )
    }

    private func invalidateRequest() {
        requestGeneration += 1
        activeTask?.cancel()
        activeTask = nil
    }

    func cancelRequest() {
        activeTask?.cancel()
        activeTask = nil
        // The generation is left alone so the stopped request still commits the
        // prose the user was already reading.
        currentState = .cancelled
    }

    func discardProposal(_ proposal: AIEditProposal) {
        updateProposalStatus(proposal, to: .discarded)
        finishReview(of: proposal)
    }

    func markProposalApplied(_ proposal: AIEditProposal, before: String, after: String) {
        var applied = proposal
        if proposal.originalDocument?.utf8.elementsEqual(before.utf8) != true {
            applied.appliedChange = .init(before: before, after: after)
        }
        updateProposalStatus(applied, to: .applied)
        finishReview(of: proposal)
    }

    private func finishReview(of proposal: AIEditProposal) {
        if activeProposal?.id == proposal.id { activeProposal = nil }
        if case .proposedEdit(let displayed) = currentState, displayed.id == proposal.id {
            currentState = .idle
        }
    }

    func markProposalReverted(_ proposal: AIEditProposal) {
        updateProposalStatus(proposal, to: .reverted)
    }

    func includeBlock(at index: Int, included: Bool, in proposal: AIEditProposal) {
        var edited = proposal
        edited.includeBlock(at: index, included: included)
        updateProposalStatus(edited, to: edited.status)
        if activeProposal?.id == edited.id { activeProposal = edited }
        if case .proposedEdit(let current) = currentState, current.id == edited.id {
            currentState = .proposedEdit(edited)
        }
    }

    private func updateProposalStatus(_ proposal: AIEditProposal, to status: AIEditProposal.EditStatus) {
        var replacement = proposal
        replacement.status = status
        conversation = conversation.map { message in
            var updated = message
            if updated.editProposal?.id == proposal.id {
                updated.editProposal = replacement
            }
            updated.blocks = updated.blocks.map { block in
                guard case .editProposal(let blockProposal) = block,
                      blockProposal.id == proposal.id else { return block }
                return .editProposal(replacement)
            }
            return updated
        }
    }

    /// Text the user already watched arrive should survive a stop or a mid-stream
    /// failure rather than vanishing from the transcript.
    private func commitPartialResponse(_ rawResponse: String, state: AIRequestState) {
        let partial = Self.decodeUnicodeEscapes(in: Self.extractPartialContent(from: rawResponse))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !partial.isEmpty {
            conversation.append(AIMessage(sender: .assistant, content: partial))
        }
        currentState = state
    }

    private func parseAndCommitResponse(
        rawResponse: String,
        originalDocument: String,
        originalHash: String,
        selectedText: String?,
        sourceDocumentID: String,
        snapshot: AIMarkdownSnapshot,
        selectedRange: Range<Int>?,
        editorSelection: Bool,
        handles: AIBlockHandles? = nil,
        canRepair: Bool = false
    ) -> String? {
        let cleanResponse = AIResponseParsing.envelope(from: rawResponse)

        guard let data = cleanResponse.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            if cleanResponse.hasPrefix("{") || cleanResponse.hasPrefix("[") {
                // The envelope is malformed — usually cut off at the output
                // limit. Keep whatever prose already arrived instead of
                // discarding the whole response.
                commitPartialResponse(
                    cleanResponse,
                    state: .failed("The model’s response was cut off before it finished. Try again, ask for a smaller change, or choose another model.")
                )
                return nil
            }
            conversation.append(AIMessage(
                sender: .assistant,
                content: Self.decodeUnicodeEscapes(in: rawResponse.trimmingCharacters(in: .whitespacesAndNewlines))
            ))
            currentState = .idle
            return nil
        }

        func completeDocument(from proposed: String) throws -> String {
            let completed: String
            if let selectedRange {
                var bytes = Data(originalDocument.utf8)
                bytes.replaceSubrange(selectedRange, with: proposed.utf8)
                completed = String(decoding: bytes, as: UTF8.self)
            } else {
                completed = try AIDocumentOperations.respectingSelection(selectedText, original: originalDocument,
                    proposed: proposed, editorSnapshot: editorSelection ? snapshot : nil)
            }
            guard !completed.utf8.elementsEqual(originalDocument.utf8) else { throw AIOperationError.empty }
            return completed
        }

        switch type {
        case "document_operations":
            guard let handles else {
                currentState = .failed("The assistant proposed changes for a document that is no longer open.")
                return nil
            }
            let summary = Self.decodeUnicodeEscapes(in: (json["summary"] as? String) ?? "Proposed changes")
            let raw = (json["operations"] as? [[String: Any]]) ?? []

            do {
                let operations = try AIDocumentOperations.decode(raw, handles: handles)
                let baseDocument = snapshot.document
                let updated = try baseDocument.applying(operations, normalizing: false)
                let rendered = snapshot.render(updated)
                let updatedMarkdown = try completeDocument(from: rendered.text)

                let changes = operations.map {
                    AIDocumentOperations.describe($0, in: baseDocument, handles: handles)
                }

                var proposal = AIEditProposal(
                    summary: summary,
                    updatedDocument: updatedMarkdown,
                    originalDocument: originalDocument,
                    originalHash: originalHash,
                    sourceDocumentID: sourceDocumentID,
                    changes: changes
                )
                if selectedText == nil { proposal.blockChanges = rendered.edits }
                activeProposal = proposal
                conversation.append(AIMessage(
                    sender: .assistant,
                    content: summary,
                    editProposal: proposal,
                    blocks: [.markdown(summary), .editProposal(proposal)]
                ))
                currentState = .proposedEdit(proposal)
            } catch {
                // A malformed or unlandable operation is reported rather than
                // half-applied — the document is never left partly edited.
                let detail = (error as? LocalizedError)?.errorDescription
                    ?? "The assistant's proposed change couldn't be applied."
                if canRepair, (error as? AIOperationError) != .selectionNotUnique { return detail }
                currentState = .failed(detail)
            }

        case "document_edit":
            guard let rawSummary = json["summary"] as? String,
                  let rewritten = json["updated_document"] as? String,
                  !rewritten.isEmpty else {
                conversation.append(AIMessage(sender: .assistant, content: "I couldn’t validate the proposed document change."))
                currentState = .failed("The edit returned by the model was incomplete.")
                return nil
            }
            let updatedDocument: String
            do {
                updatedDocument = try completeDocument(from: rewritten)
            } catch {
                currentState = .failed(error.localizedDescription)
                return nil
            }
            let summary = Self.decodeUnicodeEscapes(in: rawSummary)

            let proposal = AIEditProposal(
                summary: summary,
                updatedDocument: updatedDocument,
                originalDocument: originalDocument,
                originalHash: originalHash,
                sourceDocumentID: sourceDocumentID
            )
            activeProposal = proposal
            conversation.append(AIMessage(
                sender: .assistant,
                content: summary,
                editProposal: proposal,
                blocks: [.markdown(summary), .editProposal(proposal)]
            ))
            currentState = .proposedEdit(proposal)

        case "document_reference", "search_result":
            let content = Self.decodeUnicodeEscapes(
                in: (json["content"] as? String) ?? "Here’s the relevant place in the document."
            )
            if selectedRange == nil, let reference = makeReference(from: json) {
                conversation.append(AIMessage(
                    sender: .assistant,
                    content: content,
                    documentLocation: reference.location,
                    blocks: [.markdown(content), .documentReference(reference)]
                ))
            } else {
                conversation.append(AIMessage(sender: .assistant, content: content))
            }
            currentState = .idle

        case "chat_response", "answer":
            let content = Self.decodeUnicodeEscapes(in: (json["content"] as? String) ?? rawResponse)
            var blocks: [AIContentBlock] = [.markdown(content)]
            if selectedRange == nil, let reference = makeReference(from: json) {
                blocks.append(.documentReference(reference))
            }
            conversation.append(AIMessage(sender: .assistant, content: content, blocks: blocks))
            currentState = .idle

        case "error":
            let message = (json["message"] as? String) ?? "The model couldn’t complete that request."
            currentState = .failed(message)

        default:
            let content = Self.decodeUnicodeEscapes(in: (json["content"] as? String) ?? rawResponse)
            conversation.append(AIMessage(sender: .assistant, content: content))
            currentState = .idle
        }
        return nil
    }

    private func makeReference(from json: [String: Any]) -> DocumentReference? {
        let locationObject = (json["location"] as? [String: Any]) ?? (json["reference"] as? [String: Any])
        guard let locationObject else { return nil }

        let heading = (locationObject["heading"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let quote = (locationObject["quote"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        let location = DocumentLocation(
            heading: heading,
            quote: quote,
            startLine: locationObject["startLine"] as? Int,
            endLine: locationObject["endLine"] as? Int,
            // A model has no way to know the renderer's block IDs, so anything
            // it puts here is invented — and an invented "block-1" resolved to
            // the top of the document every time. Locations are matched on the
            // quote and heading instead.
            blockId: nil
        )

        guard heading != nil || quote != nil || location.startLine != nil else { return nil }

        let title = (locationObject["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? heading
            ?? location.displayTitle
        let preview = (locationObject["preview"] as? String) ?? quote
        return DocumentReference(title: title, preview: preview, location: location)
    }

    private func localReference(for prompt: String, in text: String) -> DocumentReference? {
        guard let term = Self.localSearchTerm(from: prompt), !term.isEmpty else { return nil }

        let index = DocumentIndex()
        index.buildIndex(from: text)
        guard let block = index.blocks.first(where: { $0.contentText.localizedCaseInsensitiveContains(term) }) else {
            return nil
        }

        let quote = block.contentText
            .components(separatedBy: .newlines)
            .first(where: { $0.localizedCaseInsensitiveContains(term) })?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let location = DocumentLocation(
            heading: block.headingTitle,
            quote: quote,
            startLine: block.lineRange.lowerBound,
            endLine: block.lineRange.upperBound,
            blockId: block.id
        )
        return DocumentReference(title: block.headingTitle ?? "Document match", preview: quote, location: location)
    }

    /// Only a literal "where …" lookup is answered locally. The previous rule
    /// fired on any prompt containing "find", "mention", or "talk about", so
    /// requests like "find the typos and fix them" never reached the model at
    /// all and came back as an unrelated document reference.
    static func localSearchTerm(from prompt: String) -> String? {
        let normalized = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count <= 200 else { return nil }

        let lowercased = normalized.lowercased()
        guard lowercased.hasPrefix("where ") else { return nil }

        // "where should I add the install steps?" is a request for the model,
        // not a lookup.
        let actionVerbs = [
            "rewrite", "fix", "change", "replace", "update", "remove", "delete",
            "translate", "summarize", "summarise", "improve", "format", "convert",
            "insert", "should i", "should it", "would you", "can i put", "do i put"
        ]
        guard !actionVerbs.contains(where: lowercased.contains) else { return nil }

        var rest = String(normalized.dropFirst("where".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Longest first, so "do i mention" wins over "do".
        let leadIns = [
            "in the document do i mention", "in this document do i mention",
            "in the document is", "in this document is",
            "does the document mention", "does this document mention",
            "does it talk about", "do you talk about", "do i talk about",
            "does it mention", "do you mention", "did i mention", "do i mention",
            "does it discuss", "do i discuss", "does it say about", "does it say",
            "exactly is", "exactly are", "is", "are", "was", "were", "does", "do", "did"
        ]
        let lowerRest = rest.lowercased()
        for leadIn in leadIns where lowerRest.hasPrefix(leadIn) {
            // Only strip a whole word: "is" must not eat the "is" in "issue".
            guard lowerRest.count == leadIn.count || lowerRest.dropFirst(leadIn.count).hasPrefix(" ") else { continue }
            rest = String(rest.dropFirst(leadIn.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }

        var term = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ?.:\"'“”"))

        for trailing in ["in the document", "in this document", "in the file", "mentioned", "discussed", "located"] {
            if term.lowercased().hasSuffix(trailing) {
                term = String(term.dropLast(trailing.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " ?.,:\"'“”"))
            }
        }

        for article in ["the ", "a ", "an ", "my ", "our "] {
            if term.lowercased().hasPrefix(article) {
                term = String(term.dropFirst(article.count))
                break
            }
        }

        term = term.trimmingCharacters(in: CharacterSet(charactersIn: " ?.,:\"'“”"))
        // One- or two-character terms match almost every document.
        return term.count >= 3 ? term : nil
    }

    private func userFacingError(for error: Error) -> String {
        if let providerError = error as? AIProviderError, let description = providerError.errorDescription {
            return description
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                return "Couldn’t reach the AI provider. Check your connection and try again."
            case .timedOut:
                return "The AI provider took too long to respond. Try again or choose a faster model."
            default:
                break
            }
        }
        return "The AI provider couldn’t complete that request. Try again or choose another model."
    }

    nonisolated static func stripCodeFence(from rawResponse: String) -> String {
        AIResponseParsing.stripCodeFence(from: rawResponse)
    }

    nonisolated static func extractPartialContent(from rawResponse: String) -> String {
        AIResponseParsing.extractPartialContent(from: rawResponse)
    }

    nonisolated static func decodeUnicodeEscapes(in text: String) -> String {
        AIResponseParsing.decodeUnicodeEscapes(in: text)
    }
}
