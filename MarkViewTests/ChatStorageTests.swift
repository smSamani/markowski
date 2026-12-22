import XCTest
import AppKit
import SwiftUI
@testable import MarkView

/// Chats hold the heaviest thing the app stores — attachment bytes — so these
/// check the two properties that make that manageable: identical files are
/// stored once, and deleting a chat actually gives the disk space back.
@MainActor
final class ChatStorageTests: XCTestCase {

    private var root: URL!
    private var store: ChatSessionStore!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("markowski-chats-\(UUID().uuidString)")
        store = ChatSessionStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Helpers

    private func image(_ seed: String) -> AIImageAttachment {
        let data = Data(seed.utf8) + Data(repeating: 0xAB, count: 2048)
        return AIImageAttachment(
            fileName: "\(seed).png",
            mimeType: "image/png",
            data: data,
            pixelSize: CGSize(width: 10, height: 10),
            thumbnail: nil
        )
    }

    private func session(
        title: String = ChatSession.untitled,
        text: String = "Hello",
        images: [AIImageAttachment] = []
    ) -> ChatSession {
        ChatSession(
            title: title,
            messages: [
                AIMessage(sender: .user, content: text, attachments: images),
                AIMessage(sender: .assistant, content: "Sure.")
            ]
        )
    }

    // MARK: - Round trip

    func testSavingAndLoadingKeepsMessagesAndImages() throws {
        let picture = image("shot")
        let saved = session(text: "What is in this picture?", images: [picture])
        store.save(saved)

        let loaded = try XCTUnwrap(store.load(saved.id))
        XCTAssertEqual(loaded.messages.count, 2)
        XCTAssertEqual(loaded.messages[0].content, "What is in this picture?")
        XCTAssertEqual(loaded.messages[0].attachments.count, 1)
        XCTAssertEqual(loaded.messages[0].attachments[0].data, picture.data)
        XCTAssertEqual(loaded.messages[0].attachments[0].fileName, "shot.png")
    }

    func testTitleComesFromTheFirstThingAsked() {
        let saved = session(text: "Summarise the Q3 report\nsecond line")
        store.save(saved)

        XCTAssertEqual(store.summaries.first?.title, "Summarise the Q3 report")
    }

    func testAnEmptyChatIsNotStored() {
        store.save(ChatSession())
        XCTAssertTrue(store.summaries.isEmpty, "An empty chat has nothing to list")
    }

    func testSummariesAreNewestFirst() {
        let older = session(text: "first")
        store.save(older)
        let newer = session(text: "second")
        store.save(newer)

        XCTAssertEqual(store.summaries.map(\.title), ["second", "first"])
    }

    // MARK: - The cache

    /// The same file in two chats must cost one file on disk. Without this,
    /// pasting one screenshot into five conversations quietly costs five times
    /// what it should.
    func testTheSameImageInTwoChatsIsStoredOnce() {
        let picture = image("identical")
        store.save(session(text: "one", images: [picture]))
        store.save(session(text: "two", images: [picture]))

        XCTAssertEqual(store.summaries.count, 2)
        XCTAssertEqual(
            store.attachments.allDigests.count, 1,
            "Identical bytes should share a single blob"
        )
    }

    func testDifferentImagesAreStoredSeparately() {
        store.save(session(text: "one", images: [image("a")]))
        store.save(session(text: "two", images: [image("b")]))
        XCTAssertEqual(store.attachments.allDigests.count, 2)
    }

    /// Deleting a chat has to take its bytes with it, or "delete" is cosmetic
    /// and the disk fills up with things the user believes they removed.
    func testDeletingAChatReclaimsItsAttachmentBytes() throws {
        let saved = session(text: "with a picture", images: [image("only")])
        store.save(saved)
        XCTAssertGreaterThan(store.attachments.totalBytes, 0)

        let freed = store.delete(saved.id)

        XCTAssertGreaterThan(freed, 0, "Deleting should report what it freed")
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertEqual(store.attachments.totalBytes, 0, "No bytes may be left behind")
        XCTAssertNil(store.load(saved.id))
    }

    /// …but only the bytes nothing else is using.
    func testDeletingOneChatKeepsAnImageAnotherChatStillUses() throws {
        let shared = image("shared")
        let first = session(text: "one", images: [shared])
        let second = session(text: "two", images: [shared])
        store.save(first)
        store.save(second)

        store.delete(first.id)

        XCTAssertEqual(store.attachments.allDigests.count, 1, "The survivor still needs it")
        let survivor = try XCTUnwrap(store.load(second.id))
        XCTAssertEqual(survivor.messages[0].attachments.first?.data, shared.data)
    }

    func testDeleteAllRemovesEveryChatAndEveryByte() {
        store.save(session(text: "one", images: [image("a")]))
        store.save(session(text: "two", images: [image("b")]))

        let freed = store.deleteAll()

        XCTAssertGreaterThan(freed, 0)
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertEqual(store.attachments.totalBytes, 0)
        XCTAssertTrue(store.attachments.allDigests.isEmpty)
    }

    func testStorageReportCountsWhatIsActuallyThere() {
        store.save(session(text: "one", images: [image("a"), image("b")]))

        let report = store.storageReport()
        XCTAssertEqual(report.chatCount, 1)
        XCTAssertGreaterThan(report.attachmentBytes, 0)
        XCTAssertEqual(report.orphanedBytes, 0, "Everything here is still referenced")
    }

    /// A blob left behind by an interrupted save belongs to nobody and should
    /// be sweepable without touching any conversation.
    func testOrphanedBlobsAreReportedAndReclaimable() {
        store.save(session(text: "kept", images: [image("kept")]))
        let strayDigest = store.attachments.store(Data(repeating: 0x11, count: 4096))

        XCTAssertTrue(store.attachments.exists(strayDigest))
        XCTAssertGreaterThan(store.storageReport().orphanedBytes, 0)

        let freed = store.reclaimOrphanedAttachments()

        XCTAssertGreaterThan(freed, 0)
        XCTAssertFalse(store.attachments.exists(strayDigest))
        XCTAssertEqual(store.storageReport().orphanedBytes, 0)
        XCTAssertEqual(store.summaries.count, 1, "Sweeping must not disturb the chats")
    }

    func testSavingTheSameChatTwiceDoesNotDuplicateIt() {
        var saved = session(text: "first version")
        store.save(saved)
        saved.messages.append(AIMessage(sender: .user, content: "more"))
        store.save(saved)

        XCTAssertEqual(store.summaries.count, 1)
        XCTAssertEqual(store.summaries.first?.messageCount, 3)
    }

    /// Chats have to survive the app closing, which is the whole point of
    /// storing them.
    func testChatsSurviveAFreshStore() throws {
        let saved = session(text: "remember me", images: [image("keep")])
        store.save(saved)

        let reopened = ChatSessionStore(root: root)
        XCTAssertEqual(reopened.summaries.count, 1)
        XCTAssertEqual(reopened.summaries.first?.title, "remember me")

        let loaded = try XCTUnwrap(reopened.load(saved.id))
        XCTAssertEqual(loaded.messages[0].attachments.count, 1)
    }

    /// A missing blob must cost you the picture, not the conversation.
    func testAChatStillOpensIfAnAttachmentWentMissing() throws {
        let saved = session(text: "text matters most", images: [image("gone")])
        store.save(saved)
        store.attachments.removeAll()

        let loaded = try XCTUnwrap(store.load(saved.id))
        XCTAssertEqual(loaded.messages[0].content, "text matters most")
        XCTAssertTrue(loaded.messages[0].attachments.isEmpty)
    }

    // MARK: - What the sidebar drives

    /// The service's own lifecycle, since that is what the New Chat button and
    /// the history rows actually call.
    func testNewChatFilesTheOldOneAndStartsEmpty() {
        let service = AIService(sessions: store)
        service.conversation = [
            AIMessage(sender: .user, content: "first question"),
            AIMessage(sender: .assistant, content: "an answer")
        ]
        let firstID = service.currentSessionID

        service.startNewChat()

        XCTAssertTrue(service.conversation.isEmpty, "The new chat starts blank")
        XCTAssertNotEqual(service.currentSessionID, firstID)
        XCTAssertEqual(store.summaries.count, 1, "The old chat was filed, not lost")
        XCTAssertEqual(store.summaries.first?.title, "first question")
    }

    func testOpeningAChatBringsItBack() throws {
        let service = AIService(sessions: store)
        service.conversation = [AIMessage(sender: .user, content: "remember this")]
        let firstID = service.currentSessionID
        service.startNewChat()

        service.openChat(firstID)

        XCTAssertEqual(service.currentSessionID, firstID)
        XCTAssertEqual(service.conversation.first?.content, "remember this")
    }

    /// Reading a chat is not a change to it — it must not jump to the top of
    /// the list just for having been opened.
    func testOpeningAChatDoesNotReorderTheHistory() {
        let service = AIService(sessions: store)
        service.conversation = [AIMessage(sender: .user, content: "older")]
        let olderID = service.currentSessionID
        service.startNewChat()
        service.conversation = [AIMessage(sender: .user, content: "newer")]
        service.startNewChat()

        XCTAssertEqual(store.summaries.map(\.title), ["newer", "older"])
        service.openChat(olderID)
        XCTAssertEqual(store.summaries.map(\.title), ["newer", "older"], "Order must be unchanged")
    }

    func testDeletingTheOpenChatClearsTheScreen() {
        let service = AIService(sessions: store)
        service.conversation = [AIMessage(sender: .user, content: "goodbye")]
        let id = service.currentSessionID

        service.deleteChat(id)

        XCTAssertTrue(service.conversation.isEmpty)
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertNotEqual(service.currentSessionID, id)
    }

    func testDeleteAllChatsClearsScreenAndDisk() {
        let service = AIService(sessions: store)
        service.conversation = [AIMessage(sender: .user, content: "one", attachments: [image("x")])]
        service.startNewChat()
        service.conversation = [AIMessage(sender: .user, content: "two")]

        service.deleteAllChats()

        XCTAssertTrue(service.conversation.isEmpty)
        XCTAssertTrue(store.summaries.isEmpty)
        XCTAssertEqual(store.attachments.totalBytes, 0)
    }

    func testAbandonedRequestCannotChangeTheNewChatsState() async throws {
        let service = AIService(sessions: store)
        service.selectedModel = AIModel(id: "mock-model-fast", displayName: "Mock", provider: .mock)
        let task = try XCTUnwrap(service.sendMessage(prompt: "Summarize", documentText: "draft",
            selectedText: nil, documentType: "md", fileURL: nil))
        service.startNewChat()
        await task.value
        XCTAssertEqual(service.currentState, .idle)
        XCTAssertTrue(service.conversation.isEmpty)
    }

    func testProposalsStayWithTheirDocumentAcrossHistoryAndFirstSave() throws {
        let first = AIService(sessions: store)
        let second = AIService(sessions: store)
        let urlA = root.appendingPathComponent("a.md")
        let urlB = root.appendingPathComponent("b.md")
        func proposal(for url: URL?) -> AIEditProposal {
            AIEditProposal(summary: "Add title", updatedDocument: "# Title", originalHash: "same",
                           sourceDocumentID: first.documentID(for: url))
        }
        let saved = try JSONDecoder().decode(AIEditProposal.self, from: JSONEncoder().encode(proposal(for: urlA)))
        XCTAssertTrue(second.owns(saved, fileURL: urlA))
        XCTAssertFalse(second.owns(saved, fileURL: urlB))
        let untitled = proposal(for: nil)
        XCTAssertTrue(first.owns(untitled, fileURL: urlA))
        XCTAssertFalse(second.owns(untitled, fileURL: nil))
        let legacy = AIEditProposal(summary: "Old", updatedDocument: "edit", originalHash: "same")
        XCTAssertFalse(first.owns(legacy, fileURL: urlA))
    }

    func testDiscardTargetsTheCardEvenWhenAnotherProposalIsActive() {
        let service = AIService(sessions: store)
        let older = AIEditProposal(summary: "Earlier", updatedDocument: "A", originalHash: "a")
        let newer = AIEditProposal(summary: "Later", updatedDocument: "B", originalHash: "b")
        service.conversation = [older, newer].map {
            AIMessage(sender: .assistant, content: $0.summary, editProposal: $0, blocks: [.editProposal($0)])
        }
        service.activeProposal = newer
        service.currentState = .proposedEdit(newer)
        service.discardProposal(older)
        XCTAssertEqual(service.conversation.map { $0.editProposal?.status }, [.discarded, .pending])
        XCTAssertEqual(service.activeProposal?.id, newer.id)
        XCTAssertEqual(service.currentState, .proposedEdit(newer))
        service.deleteAllChats()
        XCTAssertNil(service.activeProposal)
        XCTAssertEqual(service.currentState, .idle)
    }

    func testEachReplyKeepsTheStoredChatUpToDate() {
        let service = AIService(sessions: store)
        service.conversation = [AIMessage(sender: .user, content: "q")]
        XCTAssertEqual(store.summaries.first?.messageCount, 1)

        service.conversation.append(AIMessage(sender: .assistant, content: "a"))
        XCTAssertEqual(
            store.summaries.first?.messageCount, 2,
            "Saving is driven by the conversation itself, so replies are covered too"
        )
    }

    // MARK: - The header these buttons live in

    /// The assistant header put a centred title behind right-pinned controls,
    /// so adding the chat buttons pushed them straight through the wordmark.
    /// The row is an `HStack` now and cannot overlap itself — but it can still
    /// get too wide, so this pins the control budget: three buttons must leave
    /// room for the icon and title inside the narrowest inspector.
    func testHeaderControlsLeaveRoomForTheTitle() {
        let controls = HStack(spacing: 2) {
            AssistantHeaderButton(symbol: "square.and.pencil", help: "New chat") {}
            AssistantHeaderButton(symbol: "clock.arrow.circlepath", help: "History") {}
            AssistantHeaderButton(symbol: "gearshape", help: "Settings") {}
        }

        let hosting = NSHostingView(rootView: controls)
        hosting.layoutSubtreeIfNeeded()
        let width = hosting.fittingSize.width

        XCTAssertGreaterThan(width, 0)

        // The inspector never goes below 320pt. Leave the icon (30), the
        // wordmark (~90), the paddings (24) and a gap — so the controls have
        // roughly 150pt before something has to give.
        XCTAssertLessThan(
            width, 150,
            "Header controls grew to \(width)pt and will start crowding the title"
        )
    }

    func testADisabledHeaderButtonDoesNotFire() {
        var fired = false
        let button = AssistantHeaderButton(
            symbol: "square.and.pencil",
            help: "New chat",
            isEnabled: false
        ) { fired = true }

        let hosting = NSHostingView(rootView: button)
        hosting.layoutSubtreeIfNeeded()

        XCTAssertFalse(fired, "Nothing should have run just from building it")
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
    }

    func testHashingIsContentAddressed() {
        let a = AttachmentStore.hash(of: Data("same".utf8))
        let b = AttachmentStore.hash(of: Data("same".utf8))
        let c = AttachmentStore.hash(of: Data("different".utf8))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
    }
}

@MainActor
final class AIRepairLifecycleTests: XCTestCase {
    private final class ScriptedProvider: AIProvider {
        let providerType: AIProviderType = .mock
        let responses: [String]
        private(set) var contexts: [String] = []
        private(set) var histories: [[String]] = []
        private(set) var imageCounts: [Int] = []
        private(set) var historicalImageCounts: [Int] = []
        private(set) var outputLimits: [Int?] = []

        init(_ responses: [String]) { self.responses = responses }
        func fetchModels(apiKey: String) async throws -> [AIModel] { [] }
        func testConnection(apiKey: String) async throws -> Bool { true }

        func streamResponse(prompt: String, documentText: String, selectedText: String?,
                            documentType: String, history: [AIMessage], images: [AIImageAttachment],
                            blockListing: String?, model: AIModel, apiKey: String,
                            maxOutputTokens: Int?, reasoningEffort: AIReasoningEffort?) -> AsyncThrowingStream<AIStreamEvent, Error> {
            contexts.append([prompt, documentText, selectedText ?? "", blockListing ?? ""].joined(separator: "\n"))
            histories.append(history.map(\.content))
            imageCounts.append(images.count)
            historicalImageCounts.append(history.flatMap(\.attachments).count)
            let index = outputLimits.count
            outputLimits.append(maxOutputTokens)
            return AsyncThrowingStream { stream in
                guard index < responses.count else {
                    XCTFail("Unexpected extra request")
                    stream.finish()
                    return
                }
                stream.yield(.text(responses[index]))
                stream.yield(.usage(.init(inputTokens: 320, outputTokens: 80)))
                stream.finish()
            }
        }
    }

    private let invalid = #"{"type":"document_operations","operations":[{"op":"deleteBlock","block":"b999"}]}"#
    private let valid = #"{"type":"document_operations","operations":[{"op":"replaceBlock","block":"b1","markdown":"Edited"}]}"#

    private func runTurn(responses: [String], limit: Int, document: String = "Draft",
                         selection: String? = nil, selectionOnly: Bool = false, editorSelection: Bool = false,
                         images: [AIImageAttachment] = [],
                         check: (AIService, ScriptedProvider, AIModel) -> Void) async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = AITokenUsageStore(defaults: defaults)
        let provider = ScriptedProvider(responses)
        let service = AIService(sessions: ChatSessionStore(root: root), tokenUsage: store,
                                providers: [.mock: provider], credential: { _ in "" })
        let model = AIModel(id: "repair-test", displayName: "Repair test", provider: .mock)
        service.selectedModel = model
        var policy = store.policy(for: model)
        policy.tokenLimit = limit
        store.updatePolicy(policy)
        if selectionOnly { service.conversation = [AIMessage(sender: .user, content: "private-history")] }
        let task = try XCTUnwrap(service.sendMessage(prompt: "Edit", documentText: document,
            selectedText: selection, documentType: "md", fileURL: nil, images: images, selectionOnly: selectionOnly,
            editorSelection: editorSelection))
        await task.value
        check(service, provider, model)
    }

    func testRepairProducesOneProposalAndAccountsForBothAttempts() async throws {
        try await runTurn(responses: [invalid, valid], limit: 2_000) { service, provider, model in
            XCTAssertEqual(provider.outputLimits.count, 2)
            XCTAssertLessThan(provider.outputLimits.last.flatMap { $0 } ?? Int.max, 1_600)
            XCTAssertEqual(service.tokenUsageStore.usage(for: model).totalTokens, 800)
            XCTAssertEqual(service.activeProposal?.updatedDocument.trimmingCharacters(in: .whitespacesAndNewlines), "Edited")
            XCTAssertEqual(service.conversation.count, 2)
        }
    }

    func testRepairIncludesCurrentImageOnceEvenWhenHistoryOmitsImages() async throws {
        let image = AIImageAttachment(fileName: "fixture", mimeType: "image/png", data: Data([1]),
                                      pixelSize: .zero, thumbnail: nil)
        try await runTurn(responses: [invalid, valid], limit: 10_000, images: [image]) { service, provider, _ in
            XCTAssertEqual(provider.imageCounts, [1, 1])
            XCTAssertEqual(provider.historicalImageCounts, [0, 0])
            XCTAssertNotNil(service.activeProposal)
        }
    }

    func testRepairStopsWhenFirstAttemptExhaustsBudget() async throws {
        try await runTurn(responses: [invalid], limit: 400) { service, provider, model in
            XCTAssertEqual(provider.outputLimits.count, 1)
            XCTAssertEqual(service.tokenUsageStore.usage(for: model).totalTokens, 400)
            XCTAssertNil(service.activeProposal)
            guard case .failed = service.currentState else { return XCTFail("Expected budget error") }
        }
    }

    func testSecondInvalidResponseStopsWithoutAnEdit() async throws {
        try await runTurn(responses: [invalid, invalid], limit: 2_000) { service, provider, _ in
            XCTAssertEqual(provider.outputLimits.count, 2)
            XCTAssertNil(service.activeProposal)
            guard case .failed = service.currentState else { return XCTFail("Expected validation error") }
        }
    }
}

extension AIRepairLifecycleTests {
    func testEditorDiagramProposalWithAndWithoutSurroundingContext() async throws {
        let chain = "**تماس ← پیگیری**"
        let document = "private-before\n\n## نقطه شروع\n\n\(chain)\n\nprivate-after"
        let selection = "نقطه شروع\nتماس ← پیگیری"
        let diagram = "```mermaid\nflowchart TD\nA[تماس] --> B[پیگیری]\n```"
        for only in [false, true] {
            let handle = only ? "b2" : "b3"
            let response = #"{"type":"document_operations","summary":"نمودار پیشنهادی","operations":[{"op":"replaceBlock","block":"\#(handle)","markdown":"```mermaid\nflowchart TD\nA[تماس] --> B[پیگیری]\n```"}]}"#
            try await runTurn(responses: [invalid, response], limit: 4_000, document: document,
                              selection: selection, selectionOnly: only, editorSelection: true) { service, provider, _ in
                guard case .proposedEdit(let proposal) = service.currentState else { return XCTFail("Expected a proposal") }
                XCTAssertEqual(proposal.originalDocument, document)
                XCTAssertEqual(proposal.updatedDocument, document.replacingOccurrences(of: chain, with: diagram))
                XCTAssertEqual(proposal.status, .pending)
                XCTAssertEqual(service.conversation.last?.editProposal?.id, proposal.id)
                XCTAssertEqual(provider.contexts.count, 2)
                for context in provider.contexts {
                    XCTAssertTrue(context.contains("[\(handle)]\n\(chain)"))
                    XCTAssertEqual(context.contains("private-"), !only)
                }
            }
        }
    }

    func testUnchangedRewriteDoesNotCreateAProposalOrClaimSuccess() async throws {
        let response = #"{"type":"document_edit","summary":"Done","updated_document":"Draft"}"#
        try await runTurn(responses: [response], limit: 2_000) { service, _, _ in
            XCTAssertEqual(service.currentState, .failed(AIOperationError.empty.localizedDescription))
            XCTAssertNil(service.activeProposal)
            XCTAssertEqual(service.conversation.map(\.content), ["Edit"])
        }
    }

    func testRejectedEditorEditNeverClaimsSuccess() async throws {
        let response = #"{"type":"document_operations","summary":"نمودار اضافه شد","operations":[{"op":"replaceBlock","block":"b1","markdown":"Outside"}]}"#
        try await runTurn(responses: [response, response], limit: 4_000,
                          document: "Keep\n\n## نقطه شروع\n\n**تماس**", selection: "نقطه شروع\nتماس",
                          editorSelection: true) { service, provider, _ in
            XCTAssertEqual(service.currentState, .failed(AIOperationError.outsideSelection.localizedDescription))
            XCTAssertNil(service.activeProposal)
            XCTAssertEqual(provider.contexts.count, 2)
            XCTAssertEqual(service.conversation.map(\.content), ["Edit"])
        }
    }

    func testSelectionOnlyRepairKeepsFullDocumentAndHistoryLocal() async throws {
        let original = "private-prefix\n\nمتن نمونه\n\nprivate-suffix"
        try await runTurn(responses: [invalid, valid], limit: 2_000, document: original,
                          selection: "متن نمونه", selectionOnly: true) { service, provider, _ in
            XCTAssertEqual(provider.contexts.count, 2)
            XCTAssertEqual(provider.histories.first, [])
            for context in provider.contexts {
                XCTAssertTrue(context.contains("متن نمونه"))
                XCTAssertFalse(context.contains("private-"))
            }
            XCTAssertFalse(provider.histories.flatMap { $0 }.contains { $0.contains("private-") })
            XCTAssertEqual(service.activeProposal?.updatedDocument, "private-prefix\n\nEdited\n\nprivate-suffix")
        }
    }

    func testSelectionOnlyRefusesMissingOrAmbiguousPassageBeforeSending() {
        let provider = ScriptedProvider([])
        let service = AIService(providers: [.mock: provider], credential: { _ in "" })
        for selection in [nil, "", "a", "old text"] as [String?] {
            XCTAssertNil(service.sendMessage(prompt: "Edit", documentText: "aaa", selectedText: selection,
                                              documentType: "md", fileURL: nil, selectionOnly: true))
            guard case .failed = service.currentState else { return XCTFail("Expected a selection error") }
        }
        XCTAssertTrue(service.conversation.isEmpty)
        XCTAssertTrue(provider.outputLimits.isEmpty)
    }
}
