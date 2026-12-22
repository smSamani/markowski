import Foundation

extension Data {
    func uniqueRange(of needle: Data) -> Range<Int>? {
        guard !needle.isEmpty, let first = range(of: needle),
              first == range(of: needle, options: .backwards) else { return nil }
        return first
    }
}

/// Short, stable names for the blocks of a document, for the assistant to
/// address them by.
///
/// A `UUID` is the wrong thing to ask a language model to copy — long, easy to
/// corrupt, and a single wrong character means the operation lands nowhere.
/// `b1`, `b2`, `b3` are hard to get wrong, and the mapping back is exact.
struct AIBlockHandles {
    private let byHandle: [String: UUID]
    private let byID: [UUID: String]
    /// The last block of the document, for "insert at the end".
    let lastID: UUID?

    init(document: RichDocument) {
        var byHandle: [String: UUID] = [:]
        var byID: [UUID: String] = [:]

        for (index, block) in document.blocks.enumerated() {
            let handle = "b\(index + 1)"
            byHandle[handle] = block.id
            byID[block.id] = handle
        }
        self.byHandle = byHandle
        self.byID = byID
        self.lastID = document.blocks.last?.id
    }

    func id(for handle: String) -> UUID? {
        byHandle[handle.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    func handle(for id: UUID) -> String? { byID[id] }

    var count: Int { byHandle.count }
}

enum AIOperationError: LocalizedError, Equatable {
    case unknownHandle(String)
    case unknownOperation(String)
    case missingField(operation: String, field: String)
    case headerRow
    case empty
    case selectionNotUnique
    case outsideSelection

    var errorDescription: String? {
        switch self {
        case .unknownHandle(let handle):
            return "The assistant referred to “\(handle)”, which isn’t a block in this document."
        case .unknownOperation(let name):
            return "The assistant asked for “\(name)”, which isn’t something this document can do."
        case .missingField(let operation, let field):
            return "The assistant’s “\(operation)” was missing “\(field)”."
        case .headerRow:
            return "Insert or delete body rows starting at row 1. Use setCell to edit the header at row 0."
        case .selectionNotUnique:
            return "Select a unique passage in Source and request the edit again."
        case .outsideSelection:
            return "The proposed edit also changes text outside your selection. Request a smaller edit or remove the selection to edit the document."
        case .empty:
            return "The assistant proposed no changes."
        }
    }
}

/// Decodes the assistant's JSON into validated [DocumentOperation]s.
///
/// This is the whole point of Stage 4: "make this paragraph shorter" arrives as
/// one operation against one block, not a regenerated copy of the file. Nothing
/// outside the addressed blocks can change, because nothing else is described.
enum AIDocumentOperations {

    /// Extract only the replacement between the unchanged source boundaries.
    /// Block operations can normalize unrelated Markdown during serialization;
    /// in that case compare the two serialized versions, then splice into the
    /// author's original bytes. A legacy full rewrite has no such baseline.
    static func respectingSelection(_ selection: String?, original: String,
                                    proposed: String, serializedBase: String? = nil,
                                    editorSnapshot: AIMarkdownSnapshot? = nil) throws -> String {
        guard let selection, !selection.isEmpty else { return proposed }
        let needle = Data(selection.utf8)
        let source = Data(original.utf8)
        let result = Data(proposed.utf8)

        let target: Range<Int>?
        if let editorSnapshot {
            guard editorSnapshot.source == source else { throw AIOperationError.selectionNotUnique }
            target = editorSnapshot.editorRange(for: selection)
        } else {
            target = source.uniqueRange(of: needle)
        }
        guard let target else { throw AIOperationError.selectionNotUnique }

        func replacement(in base: Data, at range: Range<Int>) -> Data? {
            let head = base[..<range.lowerBound]
            let tail = base[range.upperBound...]
            guard result.count >= head.count + tail.count,
                  result.starts(with: head), result.suffix(tail.count).elementsEqual(tail) else { return nil }
            return result[head.count..<(result.count - tail.count)]
        }

        if replacement(in: source, at: target) != nil { return proposed }
        if editorSnapshot == nil, let serializedBase {
            let base = Data(serializedBase.utf8)
            if let range = base.uniqueRange(of: needle), let edit = replacement(in: base, at: range) {
                var preserved = source
                preserved.replaceSubrange(target, with: edit)
                return String(decoding: preserved, as: UTF8.self)
            }
        }
        throw AIOperationError.outsideSelection
    }

    /// Renders the document for the prompt with a handle above each block, so
    /// the model can see exactly what it is allowed to address.
    static func promptListing(for document: RichDocument, handles: AIBlockHandles) -> String {
        guard !document.blocks.isEmpty else {
            return "[EMPTY DOCUMENT — create the first content with insertBlock and omit after]"
        }

        return document.blocks.enumerated().map { index, block in
            let handle = handles.handle(for: block.id) ?? "b\(index + 1)"
            let body = MarkdownDocumentSerializer.serialize(block)
            return "[\(handle)]\n\(body)"
        }.joined(separator: "\n\n")
    }

    /// Where the next insertion "after" a block should really land, so a batch
    /// reads in the order the model wrote it.
    ///
    /// Without this, two separate `insertBlock` operations after `b2` came out
    /// reversed (each one lands directly after `b2`, in front of the last), and
    /// an insertion after a block that a `replaceBlock` had expanded into
    /// several blocks landed in the middle of the replacement.
    struct InsertionCursor {
        private var tails: [UUID: UUID] = [:]
        private var topTail: UUID?

        func start(after anchor: UUID?) -> UUID? {
            guard let anchor else { return topTail }
            return tails[anchor] ?? anchor
        }

        mutating func advance(anchor: UUID?, to last: UUID) {
            if let anchor { tails[anchor] = last } else { topTail = last }
        }
    }

    static func decode(
        _ raw: [[String: Any]],
        handles: AIBlockHandles
    ) throws -> [DocumentOperation] {
        var cursor = InsertionCursor()
        let operations = try raw.flatMap { try decode($0, handles: handles, cursor: &cursor) }
        guard !operations.isEmpty else { throw AIOperationError.empty }
        return operations
    }

    static func decode(
        _ raw: [String: Any],
        handles: AIBlockHandles
    ) throws -> [DocumentOperation] {
        var cursor = InsertionCursor()
        return try decode(raw, handles: handles, cursor: &cursor)
    }

    private static func decode(
        _ raw: [String: Any],
        handles: AIBlockHandles,
        cursor: inout InsertionCursor
    ) throws -> [DocumentOperation] {
        guard let name = (raw["op"] as? String ?? raw["operation"] as? String)?
            .trimmingCharacters(in: .whitespaces) else {
            throw AIOperationError.missingField(operation: "operation", field: "op")
        }

        func blockID(_ field: String = "block") throws -> UUID {
            guard let handle = raw[field] as? String else {
                throw AIOperationError.missingField(operation: name, field: field)
            }
            guard let id = handles.id(for: handle) else {
                throw AIOperationError.unknownHandle(handle)
            }
            return id
        }

        func markdown(_ field: String = "markdown") throws -> String {
            guard let value = raw[field] as? String else {
                throw AIOperationError.missingField(operation: name, field: field)
            }
            return value
        }

        func integer(_ field: String) throws -> Int {
            if let value = raw[field] as? Int { return value }
            if let value = raw[field] as? String, let parsed = Int(value) { return parsed }
            throw AIOperationError.missingField(operation: name, field: field)
        }

        switch name.lowercased() {
        case "replaceblock", "replace", "rewriteblock":
            let blocks = MarkdownDocumentParser.parse(try markdown()).blocks
            guard !blocks.isEmpty else {
                throw AIOperationError.missingField(operation: name, field: "markdown")
            }
            let id = try blockID()
            // The first replacement block keeps `id`; anything inserted "after"
            // this block later in the batch belongs after the whole replacement.
            if blocks.count > 1, let last = blocks.last?.id {
                cursor.advance(anchor: id, to: last)
            }
            return [.replaceBlock(id, with: blocks)]

        case "insertblock", "insert", "insertblocks", "createdocument", "setdocument":
            let blocks = MarkdownDocumentParser.parse(try markdown()).blocks
            guard !blocks.isEmpty else {
                throw AIOperationError.missingField(operation: name, field: "markdown")
            }
            if ["createdocument", "setdocument"].contains(name.lowercased()), handles.count > 0 {
                throw AIOperationError.unknownOperation(name)
            }
            // "after" is optional: absent means the top of the document.
            // "end" (or "last"/"bottom") means after the last block — models
            // asked to append a section reach for that, not for a handle.
            if raw["after"] != nil && !(raw["after"] is String) {
                throw AIOperationError.missingField(operation: name, field: "after")
            }
            let afterName = (raw["after"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased()
            let anchor: UUID?
            if let afterName, ["end", "last", "bottom"].contains(afterName) {
                anchor = handles.lastID
            } else if let afterName {
                guard let id = handles.id(for: afterName) else {
                    throw AIOperationError.unknownHandle(raw["after"] as? String ?? "")
                }
                anchor = id
            } else {
                anchor = nil
            }
            // One model operation may contain a complete multi-block Markdown
            // document. Expand it without dropping blocks and chain each
            // insertion after the previous new block so source order survives.
            var previous = cursor.start(after: anchor)
            let operations: [DocumentOperation] = blocks.map { block in
                defer { previous = block.id }
                return .insertBlock(block, after: previous)
            }
            if let last = blocks.last?.id {
                cursor.advance(anchor: anchor, to: last)
            }
            return operations

        case "deleteblock", "delete":
            return [.deleteBlock(try blockID())]

        case "moveblock", "move":
            return [.moveBlock(try blockID(), toIndex: try integer("toIndex"))]

        case "setheadinglevel", "setheading":
            return [.setHeadingLevel(block: try blockID(), level: try integer("level"))]

        case "converttoparagraph":
            return [.convertToParagraph(block: try blockID())]

        case "converttolist":
            let styleName = (raw["style"] as? String ?? "bulleted").lowercased()
            let style: ListStyle = styleName.hasPrefix("order") || styleName.hasPrefix("number")
                ? .ordered(start: 1)
                : .bulleted
            return [.convertToList(block: try blockID(), style: style)]

        case "setcell":
            let content = MarkdownDocumentParser.parseInline(try markdown())
            return [.setCell(
                block: try blockID(),
                row: try integer("row"),
                column: try integer("column"),
                content: content
            )]

        // The prompt numbers rows the way people read a table — the header is
        // row 0 — and `setCell` follows that. The document model counts body
        // rows only, so convert here; passing the number through deleted the
        // row *below* the one the model meant.
        case "inserttablerow", "addrow":
            let at = try integer("at")
            guard at > 0 else { throw AIOperationError.headerRow }
            return [.insertTableRow(block: try blockID(), at: at - 1)]

        case "deletetablerow", "deleterow":
            let at = try integer("at")
            guard at > 0 else { throw AIOperationError.headerRow }
            return [.deleteTableRow(block: try blockID(), at: at - 1)]

        case "inserttablecolumn", "addcolumn":
            return [.insertTableColumn(block: try blockID(), at: try integer("at"))]

        case "deletetablecolumn", "deletecolumn":
            return [.deleteTableColumn(block: try blockID(), at: try integer("at"))]

        case "setcolumnalignment", "setalignment":
            let value = (raw["alignment"] as? String ?? "none").lowercased()
            let alignment: TableColumnAlignment
            switch value {
            case "left": alignment = .left
            case "center", "centre": alignment = .center
            case "right": alignment = .right
            default: alignment = .none
            }
            return [.setColumnAlignment(
                block: try blockID(),
                column: try integer("column"),
                alignment: alignment
            )]

        default:
            throw AIOperationError.unknownOperation(name)
        }
    }

    /// A short, human sentence per operation, for the review UI. The point of a
    /// scoped edit is that the user can see *what* is being changed before
    /// looking at a single character of diff.
    static func describe(
        _ operation: DocumentOperation,
        in document: RichDocument,
        handles: AIBlockHandles
    ) -> String {
        func label(_ id: UUID) -> String {
            guard let index = document.index(of: id) else { return "a block" }
            let block = document.blocks[index]
            let kind: String
            switch block.content {
            case .heading(let level, _): kind = "heading \(level)"
            case .paragraph: kind = "paragraph"
            case .list: kind = "list"
            case .table: kind = "table"
            case .code: kind = "code block"
            case .quote: kind = "quote"
            case .divider: kind = "divider"
            case .raw: kind = "raw block"
            }

            let preview = block.plainText
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !preview.isEmpty else { return kind }
            return "\(kind) “\(preview.prefix(38))\(preview.count > 38 ? "…" : "")”"
        }

        switch operation {
        case .replaceBlock(let id, _): return "Rewrite \(label(id))"
        case .replaceInline(let id, _): return "Rewrite \(label(id))"
        case .setStyle(let id, _, _, _): return "Restyle text in \(label(id))"
        case .setLink(let id, _, _): return "Change a link in \(label(id))"
        case .setHeadingLevel(let id, let level):
            return level <= 0 ? "Turn \(label(id)) into body text" : "Make \(label(id)) a level \(level) heading"
        case .convertToParagraph(let id): return "Turn \(label(id)) into paragraphs"
        case .convertToList(let id, _): return "Turn \(label(id)) into a list"
        case .setCheckbox(let id, _, let checked):
            return "\(checked == true ? "Check" : "Uncheck") an item in \(label(id))"
        case .insertBlock(_, let after):
            guard let after else { return "Insert a block at the top" }
            return "Insert a block after \(label(after))"
        case .deleteBlock(let id): return "Delete \(label(id))"
        case .moveBlock(let id, let index): return "Move \(label(id)) to position \(index + 1)"
        case .setCell(let id, let row, let column, _):
            return "Set row \(row + 1), column \(column + 1) of \(label(id))"
        // `at` counts body rows; the header is row 1 to a reader.
        case .insertTableRow(let id, let at): return "Add a row at row \(at + 2) of \(label(id))"
        case .deleteTableRow(let id, let at): return "Delete row \(at + 2) of \(label(id))"
        case .insertTableColumn(let id, _): return "Add a column to \(label(id))"
        case .deleteTableColumn(let id, _): return "Delete a column from \(label(id))"
        case .setColumnAlignment(let id, let column, let alignment):
            return "Align column \(column + 1) of \(label(id)) \(alignment.rawValue)"
        }
    }
}

/// Retain the author's spelling, whitespace and line endings around AI edits.
struct AIMarkdownSnapshot {
    let document: RichDocument
    fileprivate let source: Data
    private let ranges: [UUID: Range<Int>]
    private let newline: String

    init(_ markdown: String) {
        let bytes = Data(markdown.utf8)
        source = bytes
        let hasBOM = bytes.starts(with: [0xef, 0xbb, 0xbf])
        var starts = [hasBOM ? 3 : 0]
        var ends: [Int] = []
        for index in bytes.indices where bytes[index] == 10 {
            let crlf = index > 0 && bytes[index - 1] == 13
            ends.append(crlf ? index - 1 : index)
            starts.append(index + 1)
        }
        ends.append(bytes.count)
        newline = starts.count > 1 && ends[0] + 2 == starts[1] ? "\r\n" : "\n"

        var spans: [(UUID, Range<Int>)] = []
        let body = hasBOM ? String(decoding: bytes.dropFirst(3), as: UTF8.self) : markdown
        document = MarkdownDocumentParser.parse(body.replacingOccurrences(of: "\r\n", with: "\n")) { id, lines in
            spans.append((id, starts[lines.lowerBound]..<ends[lines.upperBound - 1]))
        }
        let surviving = Set(document.blocks.map(\.id))
        var mapped: [UUID: Range<Int>] = [:]
        var previous: UUID?
        for (id, range) in spans {
            if surviving.contains(id) {
                mapped[id] = range
                previous = id
            } else if let previous, let first = mapped[previous] {
                // Normalization joins adjacent lists under their first ID.
                mapped[previous] = first.lowerBound..<range.upperBound
            }
        }
        ranges = mapped
    }

    /// TextKit separates blocks with one newline and hides Markdown syntax.
    /// Find a unique match in that same coordinate space, then use the parser's
    /// byte spans. Never pick a literal occurrence elsewhere in the source.
    func editorRange(for selection: String, selectionOnly: Bool = false) -> Range<Int>? {
        guard !selection.contains("\u{fffc}") else { return nil }
        var visible = Data()
        var spans: [(visible: Range<Int>, source: Range<Int>)] = []
        for block in document.blocks {
            guard let range = ranges[block.id] else { return nil }
            if !visible.isEmpty { visible.append(10) }
            let start = visible.count
            visible.append(contentsOf: editorText(for: block).utf8)
            spans.append((start..<visible.count, range))
        }

        guard let match = visible.uniqueRange(of: Data(selection.utf8)),
              let first = spans.firstIndex(where: { $0.visible.contains(match.lowerBound) }),
              let last = spans.lastIndex(where: { $0.visible.contains(match.upperBound - 1) }) else { return nil }

        // Only whole blocks include their markup. For a partial boundary
        // require a literal, unambiguous fragment inside that specific block.
        func boundary(_ index: Int) -> Range<Int>? {
            let span = spans[index]
            let part = match.clamped(to: span.visible)
            if part == span.visible { return span.source }
            guard let literal = source[span.source].uniqueRange(of: visible[part]) else { return nil }
            // The only verbatim hit might be a URL behind a formatted label.
            // Check that replacing it changes exactly the selected visible text.
            if hasHiddenContent(document.blocks[index]) {
                let marker = "X".utf8
                var probe = source[span.source]
                probe.replaceSubrange(literal, with: marker)
                let parsed = AIMarkdownSnapshot(String(decoding: probe, as: UTF8.self)).document
                guard let block = parsed.blocks.first, parsed.blocks.count == 1 else { return nil }
                var expected = visible[span.visible]
                expected.replaceSubrange(part, with: marker)
                guard editorText(for: block).utf8.elementsEqual(expected) else { return nil }
            }
            return literal
        }
        guard let head = boundary(first), let tail = first == last ? head : boundary(last) else { return nil }
        let target = head.lowerBound..<tail.upperBound
        // A rendered link hides its destination. Don't share invisible data
        // when the user has only agreed to share the visible excerpt.
        if selectionOnly, !source[target].elementsEqual(selection.utf8),
           document.blocks[first...last].contains(where: hasHiddenContent) { return nil }
        return target
    }

    private func hasHiddenContent(_ block: RichBlock) -> Bool {
        switch block.content {
        case .paragraph(let text), .heading(_, let text):
            return text.runs.contains { $0.link != nil }
        case .list(_, let items):
            return items.contains { $0.content.runs.contains { $0.link != nil } }
        case .quote(let blocks): return blocks.contains(where: hasHiddenContent)
        case .code(let language, _): return language != nil
        case .table: return true
        case .divider, .raw: return false
        }
    }

    /// Mirror RichTextRenderer's generated markers and attachment placeholders.
    private func editorText(for block: RichBlock) -> String {
        switch block.content {
        case .table: return "\u{fffc}"
        case .divider: return " "
        case .paragraph(let text) where text.runs.count == 2 && text.runs[0].text == "!"
            && text.runs[0].link == nil && text.runs[1].link?.isEmpty == false:
            return "\u{fffc}"
        case .list(let style, let items):
            return items.enumerated().map { index, item in
                let marker: String
                if let checked = item.checkbox { marker = checked ? "☑" : "☐" }
                else if case .ordered(let start) = style { marker = "\(start + index)." }
                else { marker = "•" }
                return marker + "\t" + item.content.plainText
            }.joined(separator: "\n")
        default: return block.plainText
        }
    }

    func render(_ updated: RichDocument) -> (text: String, edits: [AIEditProposal.BlockChange]?) {
        let originals = document.blocks
        let indices = Dictionary(uniqueKeysWithValues: originals.indices.map { (originals[$0].id, $0) })
        var independent = originals.map(\.id) == updated.blocks.map(\.id)
        var edits: [AIEditProposal.BlockChange] = []
        var output = Data()
        output.reserveCapacity(source.count)
        if let first = originals.first, let firstRange = ranges[first.id] {
            output.append(source[..<firstRange.lowerBound])
        } else {
            output.append(source)
            if !updated.blocks.isEmpty, source.last == 32 || source.last == 9 {
                output.append(contentsOf: newline.utf8)
            }
        }

        var previous: Int?
        for (position, block) in updated.blocks.enumerated() {
            let index = indices[block.id]
            let range = ranges[block.id]
            if position > 0 {
                if let previous, let index, index == previous + 1,
                   let left = ranges[originals[previous].id], let range {
                    let gap = source[left.upperBound..<range.lowerBound]
                    output.append(gap)
                    // A changed block type can turn two adjacent lines into one
                    // paragraph, list or quote. Keep that boundary in the batch.
                    if gap.count <= 2, gap.elementsEqual([10]) || gap.elementsEqual([13, 10]),
                       (!sameKind(originals[index], block) ||
                        !sameKind(originals[previous], updated.blocks[position - 1])) {
                        output.append(gap)
                        independent = false
                    }
                } else {
                    output.append(contentsOf: (newline + newline).utf8)
                }
            }
            if let index, let range, originals[index] == block {
                output.append(source[range])
            } else {
                let replacement = MarkdownDocumentSerializer.serialize(block)
                    .replacingOccurrences(of: "\n", with: newline)
                output.append(contentsOf: replacement.utf8)
                if independent, let range {
                    let preview = String(block.plainText.prefix(64))
                    edits.append(.init(range: range, replacement: replacement,
                                       label: "Block \(position + 1) · \(preview)"))
                }
            }
            previous = index
        }
        if let last = originals.last, let lastRange = ranges[last.id] {
            output.append(source[lastRange.upperBound...])
        }
        return (String(decoding: output, as: UTF8.self), independent && edits.count > 1 ? edits : nil)
    }

    private func sameKind(_ left: RichBlock, _ right: RichBlock) -> Bool {
        switch (left.content, right.content) {
        case (.paragraph, .paragraph), (.heading, .heading), (.list, .list), (.quote, .quote),
             (.code, .code), (.table, .table), (.divider, .divider), (.raw, .raw):
            return true
        default:
            return false
        }
    }
}
