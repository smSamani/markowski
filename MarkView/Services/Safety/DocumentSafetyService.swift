import Foundation
import CryptoKit

struct DocumentSafetyService {
    static func computeHash(text: String) -> String {
        let inputData = Data(text.utf8)
        let hashed = SHA256.hash(data: inputData)
        return hashed.compactMap { String(format: "%02x", $0) }.joined()
    }

    /// Autosave can lag behind the editor. Confirm that disk is a known
    /// version before merging local edits against the proposal's snapshot.
    static func diskConflict(currentText: String, fileURL: URL?, lastSyncedText: String?) -> String? {
        guard let fileURL else { return nil }
        guard let diskText = try? DocumentLoader.loadString(from: fileURL) else {
            return "Markowski couldn’t read the file. Check that it is accessible and try again."
        }
        guard diskText.utf8.elementsEqual(currentText.utf8)
                || lastSyncedText.map({ diskText.utf8.elementsEqual($0.utf8) }) == true else {
            return "The file changed on disk. Review the version on disk before changing this document."
        }
        return nil
    }

    /// Writes a document straight to disk.
    ///
    /// - Warning: Not for a file owned by `DocumentGroup`. `NSDocument`
    ///   autosaves those itself and tracks their modification date; a write it
    ///   did not make looks to it like another application editing the file,
    ///   and it stops autosaving to ask "Save Anyway or Revert?". Mutating
    ///   `document.text` is all an open document needs. This exists for files
    ///   nothing else owns.
    static func saveDocumentSafely(to fileURL: URL?, content: String) throws {
        guard let url = fileURL else { return }
        let data = Data(content.utf8)
        try data.write(to: url, options: [.atomic])
    }

    static func validateMermaidSyntax(content: String) -> (isValid: Bool, error: String?) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "Empty Mermaid document") }

        let validDiagramHeaders = [
            "graph", "flowchart", "sequenceDiagram", "classDiagram",
            "stateDiagram", "erDiagram", "gantt", "pie", "gitGraph", "mindmap"
        ]

        let lines = trimmed.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let firstLine = lines.first(where: { !$0.isEmpty && !$0.hasPrefix("%%") }) else {
            return (false, "No valid Mermaid diagram type declared")
        }

        let hasValidHeader = validDiagramHeaders.contains { header in
            firstLine.hasPrefix(header)
        }

        if !hasValidHeader {
            return (false, "Unrecognized Mermaid diagram type: '\(firstLine)'")
        }

        return (true, nil)
    }
}
