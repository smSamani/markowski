import Foundation

enum DiffType: Equatable {
    case added
    case removed
    case same
}

struct DiffLine: Identifiable, Equatable {
    let id = UUID()
    let type: DiffType
    let text: String
}

struct DiffSummary {
    let additions: Int
    let deletions: Int
    let lines: [DiffLine]
}

struct DiffEngine {
    /// Above this the LCS matrix costs more than the diff is worth. A 1,000 ×
    /// 1,000 alignment is already 8 MB and several hundred milliseconds.
    private static let maximumMatrixCells = 1_000_000

    static func computeDiff(original: String, modified: String) -> DiffSummary {
        let origLines = original.components(separatedBy: "\n")
        let modLines = modified.components(separatedBy: "\n")

        // Nearly every proposal rewrites a small region of a large document.
        // Peeling the identical head and tail first keeps the O(n·m) matrix
        // scoped to the part that actually differs — without it a 2,000-line
        // document allocates a 4,000,000-cell matrix, and the sidebar rebuilds
        // this diff on every SwiftUI body evaluation.
        var prefix = 0
        while prefix < origLines.count,
              prefix < modLines.count,
              origLines[prefix] == modLines[prefix] {
            prefix += 1
        }

        var suffix = 0
        while suffix < origLines.count - prefix,
              suffix < modLines.count - prefix,
              origLines[origLines.count - 1 - suffix] == modLines[modLines.count - 1 - suffix] {
            suffix += 1
        }

        let origMiddle = Array(origLines[prefix..<(origLines.count - suffix)])
        let modMiddle = Array(modLines[prefix..<(modLines.count - suffix)])

        var result: [DiffLine] = origLines[0..<prefix].map { DiffLine(type: .same, text: $0) }
        result += alignedDiff(origMiddle, modMiddle)
        result += origLines[(origLines.count - suffix)...].map { DiffLine(type: .same, text: $0) }

        let additions = result.filter { $0.type == .added }.count
        let deletions = result.filter { $0.type == .removed }.count

        return DiffSummary(additions: additions, deletions: deletions, lines: result)
    }

    /// Longest Common Subsequence (LCS) line diff of the differing region.
    private static func alignedDiff(_ origLines: [String], _ modLines: [String]) -> [DiffLine] {
        if origLines.isEmpty { return modLines.map { DiffLine(type: .added, text: $0) } }
        if modLines.isEmpty { return origLines.map { DiffLine(type: .removed, text: $0) } }

        guard origLines.count * modLines.count <= maximumMatrixCells else {
            // Too large to align line by line; report it as a wholesale
            // replacement rather than freezing the UI.
            return origLines.map { DiffLine(type: .removed, text: $0) }
                + modLines.map { DiffLine(type: .added, text: $0) }
        }

        let matrix = lcsMatrix(origLines, modLines)

        var i = origLines.count
        var j = modLines.count
        var tempLines: [DiffLine] = []

        while i > 0 || j > 0 {
            if i > 0 && j > 0 && origLines[i - 1] == modLines[j - 1] {
                tempLines.append(DiffLine(type: .same, text: origLines[i - 1]))
                i -= 1
                j -= 1
            } else if j > 0 && (i == 0 || matrix[i][j - 1] >= matrix[i - 1][j]) {
                tempLines.append(DiffLine(type: .added, text: modLines[j - 1]))
                j -= 1
            } else if i > 0 && (j == 0 || matrix[i][j - 1] < matrix[i - 1][j]) {
                tempLines.append(DiffLine(type: .removed, text: origLines[i - 1]))
                i -= 1
            }
        }

        return tempLines.reversed()
    }

    static func firstChangedLine(original: String, modified: String) -> Int {
        let summary = computeDiff(original: original, modified: modified)
        var originalLine = 1

        for line in summary.lines {
            switch line.type {
            case .same:
                originalLine += 1
            case .removed:
                return originalLine
            case .added:
                return originalLine
            }
        }

        return max(1, originalLine)
    }

    private static func lcsMatrix(_ a: [String], _ b: [String]) -> [[Int]] {
        let m = a.count
        let n = b.count
        var matrix = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)

        for i in 0..<m {
            for j in 0..<n {
                if a[i] == b[j] {
                    matrix[i + 1][j + 1] = matrix[i][j] + 1
                } else {
                    matrix[i + 1][j + 1] = max(matrix[i + 1][j], matrix[i][j + 1])
                }
            }
        }
        return matrix
    }
}

/// Line-based three-way merge (diff3).
///
/// An AI proposal is computed against the document as it was when the request
/// was sent. By the time the user presses Apply they may have kept typing —
/// and replacing the whole document with the proposal's copy silently threw
/// that typing away. Merging applies the proposal's change (base → theirs) on
/// top of what the user has now (ours), and only stops when both touched the
/// same lines.
enum ThreeWayMerge {
    enum Result: Equatable {
        case merged(String)
        /// Both sides changed the same region; the caller must ask.
        case conflict
    }

    /// Above this an alignment is not worth its cost; the differing middle is
    /// then treated as one region, which is still correct, only coarser.
    private static let maximumMatrixCells = 1_000_000

    static func merge(base: String, ours: String, theirs: String) -> Result {
        if ours.utf8.elementsEqual(base.utf8) { return .merged(theirs) }
        if theirs.utf8.elementsEqual(base.utf8) || ours.utf8.elementsEqual(theirs.utf8) { return .merged(ours) }

        // Exact bytes preserve CRLF and decomposed Unicode even when two
        // visually identical lines compare equal under Swift String equality.
        func lines(_ text: String) -> [Data] {
            text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        }
        let original = lines(base)
        let edits = (changes(original, lines(ours)) + changes(original, lines(theirs))).sorted {
            if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
            return $0.range.upperBound < $1.range.upperBound
        }
        var output: [Data] = []
        var cursor = 0
        var previous: Change?
        for change in edits {
            if change == previous { continue }
            guard change.range.lowerBound >= cursor else { return .conflict }
            if change.range.isEmpty && previous?.range == change.range { return .conflict }
            output.append(contentsOf: original[cursor..<change.range.lowerBound])
            output.append(contentsOf: change.lines)
            cursor = change.range.upperBound
            previous = change
        }
        output.append(contentsOf: original[cursor...])
        return .merged(output.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n"))
    }

    private struct Change: Equatable {
        let range: Range<Int>
        let lines: [Data]
    }

    private static func changes(_ base: [Data], _ edited: [Data]) -> [Change] {
        var result: [Change] = []
        var baseStart = 0, editedStart = 0
        let alignment = matches(base, edited)
        for index in 0...base.count {
            let boundary = index == base.count ? edited.count : alignment[index]
            guard let boundary else { continue }
            if baseStart < index || editedStart < boundary {
                result.append(Change(range: baseStart..<index, lines: Array(edited[editedStart..<boundary])))
            }
            baseStart = index + 1
            editedStart = boundary + 1
        }
        return result
    }

    /// For each line of `a`, the index of the line of `b` it aligns with in a
    /// longest common subsequence, or nil.
    private static func matches(_ a: [Data], _ b: [Data]) -> [Int?] {
        var result = [Int?](repeating: nil, count: a.count)

        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] {
            result[prefix] = prefix
            prefix += 1
        }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            result[a.count - 1 - suffix] = b.count - 1 - suffix
            suffix += 1
        }

        let aMid = Array(a[prefix..<(a.count - suffix)])
        let bMid = Array(b[prefix..<(b.count - suffix)])
        guard !aMid.isEmpty, !bMid.isEmpty, aMid.count * bMid.count <= maximumMatrixCells else { return result }

        let m = aMid.count, n = bMid.count
        var table = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                table[i][j] = aMid[i] == bMid[j]
                    ? table[i + 1][j + 1] + 1
                    : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var (i, j) = (0, 0)
        while i < m, j < n {
            if aMid[i] == bMid[j] {
                result[prefix + i] = prefix + j
                i += 1; j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }
}
