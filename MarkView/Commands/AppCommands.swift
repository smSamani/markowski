import AppKit
import SwiftUI

struct AppCommands: Commands {
    @FocusedValue(\.documentFind) private var find
    @FocusedValue(\.documentZoom) private var zoom

    var body: some Commands {
        SidebarCommands()
        UtilityCommands()

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { find?.presentSearch() }
                .keyboardShortcut("f")
                .disabled(find == nil)
            Button("Find Next") { find?.nextMatch() }
                .keyboardShortcut("g")
                .disabled(find == nil)
            Button("Find Previous") { find?.previousMatch() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(find == nil)
        }

        CommandGroup(before: .toolbar) {
            Button("Zoom In") { zoom?.zoomIn() }
                .keyboardShortcut("+")
                .disabled((zoom?.percent ?? 250) >= 250)
            Button("Zoom Out") { zoom?.zoomOut() }
                .keyboardShortcut("-")
                .disabled((zoom?.percent ?? 50) <= 50)
            Button("Actual Size") { zoom?.reset() }
                .keyboardShortcut("0")
                .disabled(zoom == nil)
        }
        
        CommandGroup(replacing: .newItem) {
            Button("New Markdown File") {
                DocumentActions.createMarkdownDocument()
            }
            .keyboardShortcut("n", modifiers: .command)

            Divider()

            Button("Open…") {
                DocumentActions.chooseAndOpenDocument()
            }
            .keyboardShortcut("o", modifiers: .command)
        }
    }
}

struct DocumentZoomCommands {
    let percent: Int
    let zoomIn: () -> Void
    let zoomOut: () -> Void
    let reset: () -> Void
}

private struct DocumentZoomKey: FocusedValueKey {
    typealias Value = DocumentZoomCommands
}

private struct DocumentFindKey: FocusedValueKey {
    typealias Value = DocumentNavigator
}

extension FocusedValues {
    var documentFind: DocumentNavigator? {
        get { self[DocumentFindKey.self] }
        set { self[DocumentFindKey.self] = newValue }
    }

    var documentZoom: DocumentZoomCommands? {
        get { self[DocumentZoomKey.self] }
        set { self[DocumentZoomKey.self] = newValue }
    }
}

struct UtilityCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { openWindow(id: "software-update") }
        }
        CommandGroup(after: .help) {
            Button("Keyboard Shortcuts…") { openWindow(id: "keyboard-shortcuts") }
                .keyboardShortcut("/", modifiers: [.command, .option])
        }
    }
}

struct ShortcutReference: View {
    private let groups = [
        ("Document", [("Zoom in", "⌘+  /  ⌘="), ("Zoom out", "⌘−"), ("Actual size", "⌘0"),
                      ("New Markdown file", "⌘N"), ("Open", "⌘O"), ("Save", "⌘S")]),
        ("Find", [("Find in document", "⌘F"), ("Next match", "⌘G"), ("Previous match", "⇧⌘G"),
                  ("Close find bar", "Esc")]),
        ("Writing and AI", [("Show formatting panel", "⌥⌘F"), ("Show AI panel", "⌥⌘A"), ("New chat", "⌥⌘N"),
                            ("Send message", "Return"), ("New line in message", "⇧Return")]),
        ("Editor selection", [("Bold", "⌘B"), ("Italic", "⌘I"), ("Inline code", "⌘E"),
                              ("Strikethrough", "⇧⌘X"), ("Insert link", "⌘K")]),
        ("Help", [("Keyboard shortcuts", "⌥⌘/")])
    ]

    var body: some View {
        List {
            ForEach(groups, id: \.0) { group in
                Section(group.0) {
                    ForEach(group.1, id: \.0) { row in
                        LabeledContent(row.0) {
                            Text(row.1).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .listStyle(.inset)
        .frame(minWidth: 350, minHeight: 320)
    }
}
