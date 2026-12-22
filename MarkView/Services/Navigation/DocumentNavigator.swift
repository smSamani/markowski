import AppKit
import Foundation
import SwiftUI
import WebKit

struct SearchMatch: Identifiable, Equatable {
    var id: Int { range.location }
    let lineNumber: Int
    let lineText: String
    let range: NSRange
}

/// Keep ranges in the original UTF-16 coordinates used by NSTextView.
/// Only the query is transformed, so neither marks nor emoji shift a hit.
enum DocumentSearch {
    static func matches(query: String, in text: String) -> [SearchMatch] {
        let words = query.unicodeScalars.split { $0.properties.isWhitespace || $0.value == 0x200C }
        guard !words.isEmpty else { return [] }
        let pattern = words.map { word in
            word.map { scalar -> String in
                switch scalar {
                case "ی", "ي", "ى": return "[یيى]"
                case "ک", "ك": return "[کك]"
                default: return NSRegularExpression.escapedPattern(for: String(scalar))
                }
            }.joined()
        }.joined(separator: #"[\s\u200C]+"#)
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }

        let source = text as NSString
        var matches: [SearchMatch] = []
        var line = 0
        var nextLine = 0
        expression.enumerateMatches(in: text, range: NSRange(location: 0, length: source.length)) { result, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let range = result?.range else { return }
            // A monotonic cursor visits each line at most once.
            while nextLine <= range.location {
                line += 1
                nextLine = NSMaxRange(source.lineRange(for: NSRange(location: nextLine, length: 0)))
            }
            matches.append(SearchMatch(lineNumber: line, lineText: source.substring(with: range), range: range))
        }
        return matches
    }
}

@MainActor
final class PreviewBridge {
    weak var webView: WKWebView?

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func scrollToBlock(_ blockID: String, reduceMotion: Bool) {
        evaluate("scrollToBlock(\(json(blockID)), \(reduceMotion ? "true" : "false"));")
    }

    func highlightSearchMatches(query: String, currentIndex: Int, completion: @escaping (Int) -> Void) {
        webView?.evaluateJavaScript("highlightSearchMatches(\(json(query)), \(currentIndex));") { result, _ in
            completion(result as? Int ?? 0)
        }
    }

    func setCurrentSearchMatch(_ index: Int) {
        evaluate("setCurrentSearchMatch(\(index));")
    }

    func clearSearch() {
        evaluate("clearSearchHighlights();")
    }

    func find(_ query: String) {
        evaluate("findText(\(json(query)));" )
    }

    /// Tries semantic candidates in order and stops at the first visible hit.
    /// This matters for rendered-only content such as Mermaid: the reference
    /// may quote `sequenceDiagram`, but that source token disappears when the
    /// diagram becomes SVG, while its surrounding heading remains visible.
    func findFirst(_ queries: [String]) {
        let unique = queries.reduce(into: [String]()) { result, query in
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !result.contains(trimmed) else { return }
            result.append(trimmed)
        }
        guard !unique.isEmpty else { return }
        let attempts = unique.map { "findText(\(json($0)))" }.joined(separator: " || ")
        evaluate("\(attempts);")
    }

    private func evaluate(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func json(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return String(encoded.dropFirst().dropLast())
    }
}

@MainActor
final class DocumentNavigator: ObservableObject {
    private let documentIndex = DocumentIndex()
    private var needsIndex = true
    private var documentText = ""
    private var surface: ViewMode = .source
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var matchedQuery = ""
    @Published private var previewMatchCount = 0
    @Published private(set) var focusRequest = 0
    @Published private(set) var isSearching = false
    private(set) var isRevealingMatch = false
    var matchCount: Int { surface == .preview ? previewMatchCount : searchMatches.count }

    @Published var searchQuery = ""
    @Published var searchMatches: [SearchMatch] = []
    @Published var selectedMatchIndex: Int?
    @Published var isSearchPresented = false

    let previewBridge = PreviewBridge()
    weak var webView: WKWebView?
    weak var sourceTextView: NSTextView?
    /// The WYSIWYG canvas, when it is the active surface. It holds rendered
    /// text rather than Markdown, so it is located by text rather than by
    /// source line number.
    weak var canvasTextView: NSTextView?
    private var pendingSourceLine: Int?

    func attachCanvas(_ textView: NSTextView) {
        canvasTextView = textView
        surface = .editor
        refreshSearch()
    }

    func attachSource(_ textView: NSTextView) {
        guard surface != .source || sourceTextView !== textView else { return }
        sourceTextView = textView
        surface = .source
        sourceViewReady()
        refreshSearch()
    }

    func attachPreview(_ webView: WKWebView) {
        self.webView = webView
        previewBridge.attach(webView)
        surface = .preview
        refreshSearch()
    }

    func previewRendered(_ webView: WKWebView) {
        guard surface == .preview, webView === self.webView else { return }
        refreshSearch()
    }

    func updateDocumentText(_ text: String) {
        documentText = text
        needsIndex = true
        // A preview render reports completion after its asynchronous diagrams.
        if surface != .preview { refreshSearch(reveal: false) }
    }

    // MARK: - Shared document navigation

    func navigateToLocation(_ location: DocumentLocation, text: String, viewMode: ViewMode, reduceMotion: Bool) {
        if needsIndex {
            documentIndex.buildIndex(from: text)
            needsIndex = false
        }
        let block = documentIndex.resolveLocation(location)

        switch viewMode {
        case .preview:
            // The renderer numbers `block-N` over rendered DOM children while
            // `DocumentIndex` numbers them over source paragraphs, so the two
            // ID spaces disagree. Locate by text, which is stable across both,
            // and only use an ID the renderer itself produced.
            let candidates = [location.quote, location.heading, block?.contentText]
                .compactMap { $0 }
                .flatMap { DocumentIndex.quoteCandidates(for: $0) }
            if !candidates.isEmpty {
                previewBridge.findFirst(candidates)
            } else if let blockID = location.blockId {
                previewBridge.scrollToBlock(blockID, reduceMotion: reduceMotion)
            }

        case .editor:
            // The canvas shows rendered text — there is no `## ` in it — so a
            // source line number means nothing here. Find the words instead.
            let needles = [location.quote, location.heading, block?.contentText]
                .compactMap { $0 }
                .flatMap { DocumentIndex.quoteCandidates(for: $0) }
            revealInCanvas(needles)

        case .source:
            let targetLine = block?.lineRange.lowerBound ?? location.startLine ?? 1
            scrollSourceToLine(targetLine)
        }
    }

    /// Selects the first candidate that is actually present in the canvas.
    ///
    /// Returns whether anything was found, so a citation that leads nowhere can
    /// be reported rather than silently doing nothing.
    @discardableResult
    private func revealInCanvas(_ candidates: [String]) -> Bool {
        guard let textView = canvasTextView else { return false }
        let haystack = textView.string as NSString

        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 3 else { continue }

            if let range = locate(trimmed, in: haystack) {
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
                textView.showFindIndicator(for: range)
                return true
            }
        }

        // Nothing matched whole; try the opening words. A model routinely
        // reflows or trims the tail of what it quotes, rarely the start.
        for candidate in candidates {
            let words = candidate.split(separator: " ")
            guard words.count > 3 else { continue }
            let opening = words.prefix(min(6, words.count - 1)).joined(separator: " ")
            guard opening.count >= 6, let range = locate(opening, in: haystack) else { continue }

            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            textView.showFindIndicator(for: range)
            return true
        }
        return false
    }

    /// Finds `needle` in `haystack`, tolerating the whitespace differences
    /// between a quoted source line and the laid-out document.
    private func locate(_ needle: String, in haystack: NSString) -> NSRange? {
        let direct = haystack.range(of: needle, options: [.caseInsensitive])
        if direct.location != NSNotFound { return direct }

        // Collapse runs of whitespace on both sides, keeping a map back to the
        // original offsets so the caret still lands in the right place.
        var flattened = ""
        var offsets: [Int] = []
        var previousWasSpace = false

        for index in 0..<haystack.length {
            let character = Character(UnicodeScalar(haystack.character(at: index)) ?? " ")
            if character.isWhitespace || character.isNewline {
                if previousWasSpace || flattened.isEmpty { continue }
                flattened.append(" ")
                offsets.append(index)
                previousWasSpace = true
            } else {
                flattened.append(character)
                offsets.append(index)
                previousWasSpace = false
            }
        }

        let flatNeedle = needle
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard flatNeedle.count >= 3,
              let found = flattened.range(of: flatNeedle, options: [.caseInsensitive]) else {
            return nil
        }

        let start = flattened.distance(from: flattened.startIndex, to: found.lowerBound)
        let end = flattened.distance(from: flattened.startIndex, to: found.upperBound)
        guard start < offsets.count, end > 0, end <= offsets.count else { return nil }

        let location = offsets[start]
        let upper = end < offsets.count ? offsets[end] : haystack.length
        guard upper > location else { return nil }
        return NSRange(location: location, length: upper - location)
    }

    func scrollSourceToLine(_ lineNumber: Int) {
        guard let textView = sourceTextView else {
            pendingSourceLine = max(1, lineNumber)
            return
        }
        scrollSource(textView: textView, toLine: lineNumber)
    }

    func sourceViewReady() {
        guard let pendingSourceLine else { return }
        self.pendingSourceLine = nil
        scrollSourceToLine(pendingSourceLine)
    }

    private func scrollSource(textView: NSTextView, toLine lineNumber: Int) {
        let string = textView.string as NSString
        var currentLine = 1
        var targetIndex = 0

        string.enumerateSubstrings(
            in: NSRange(location: 0, length: string.length),
            options: [.byLines, .substringNotRequired]
        ) { _, range, _, stop in
            if currentLine == lineNumber {
                targetIndex = range.location
                stop.pointee = true
            }
            currentLine += 1
        }

        let targetRange = NSRange(location: targetIndex, length: 0)
        textView.setSelectedRange(targetRange)
        textView.scrollRangeToVisible(targetRange)
        textView.showFindIndicator(for: targetRange)
    }

    // MARK: - Search

    func presentSearch() {
        isSearchPresented = true
        focusRequest += 1
    }

    func closeSearch() {
        isSearchPresented = false
        cancelSearch()
        clearMatches()
    }

    private func cancelSearch() {
        searchGeneration += 1
        searchTask?.cancel()
        searchTask = nil
    }

    private func clearMatches() {
        previewBridge.clearSearch()
        searchMatches = []
        previewMatchCount = 0
        selectedMatchIndex = nil
        isSearching = false
    }

    func setQuery(_ query: String) {
        searchQuery = query
        cancelSearch()
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clearMatches()
        } else {
            isSearching = true
            refreshSearch()
        }
    }

    /// Coalesce typing and wait for SwiftUI to install the new text view.
    /// Updating the count after an edit must never move the user's caret.
    func refreshSearch(reveal: Bool = true) {
        guard isSearchPresented, !searchQuery.isEmpty else { return }
        cancelSearch()
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, !Task.isCancelled else { return }
            let query = self.searchQuery
            if self.surface == .preview {
                self.searchPreview(query)
                return
            }
            let text = self.activeTextView?.string ?? self.documentText
            let work = Task.detached(priority: .userInitiated) { DocumentSearch.matches(query: query, in: text) }
            let matches = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            self.show(matches, query: query, reveal: reveal)
        }
    }

    private var activeTextView: NSTextView? {
        surface == .editor ? canvasTextView : sourceTextView
    }

    func performSearch(query: String, in text: String) {
        cancelSearch()
        searchQuery = query
        if surface == .preview {
            searchPreview(query)
        } else {
            show(DocumentSearch.matches(query: query, in: activeTextView?.string ?? text), query: query, reveal: true)
        }
    }

    private func searchPreview(_ query: String) {
        let generation = searchGeneration
        let index = matchedQuery == query ? selectedMatchIndex ?? 0 : 0
        previewBridge.highlightSearchMatches(query: query, currentIndex: index) { [weak self] count in
            guard let self, self.searchGeneration == generation, self.surface == .preview else { return }
            self.matchedQuery = query
            self.searchMatches = []
            self.previewMatchCount = count
            self.selectedMatchIndex = count > 0 ? min(index, count - 1) : nil
            self.isSearching = false
        }
    }

    private func show(_ matches: [SearchMatch], query: String, reveal: Bool) {
        let index = matchedQuery == query ? selectedMatchIndex ?? 0 : 0
        matchedQuery = query
        searchMatches = matches
        selectedMatchIndex = matches.isEmpty ? nil : min(index, matches.count - 1)
        isSearching = false
        if reveal { highlightCurrentMatch() }
    }

    func nextMatch() { move(by: 1) }
    func previousMatch() { move(by: -1) }

    private func move(by delta: Int) {
        guard !isSearching, let current = selectedMatchIndex, matchCount > 0 else { return }
        selectedMatchIndex = (current + delta + matchCount) % matchCount
        highlightCurrentMatch()
    }

    private func highlightCurrentMatch() {
        guard let index = selectedMatchIndex else { return }
        if surface == .preview {
            previewBridge.setCurrentSearchMatch(index)
            return
        }
        guard let textView = activeTextView, searchMatches.indices.contains(index) else { return }
        let match = searchMatches[index]
        let string = textView.string as NSString
        guard NSMaxRange(match.range) <= string.length, string.substring(with: match.range) == match.lineText else {
            refreshSearch()
            return
        }
        isRevealingMatch = true
        defer { isRevealingMatch = false }
        textView.setSelectedRange(match.range)
        textView.scrollRangeToVisible(match.range)
        textView.showFindIndicator(for: match.range)
    }
}
