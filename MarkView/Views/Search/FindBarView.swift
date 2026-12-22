import SwiftUI

struct FindBarView: View {
    @ObservedObject var navigator: DocumentNavigator
    let onClose: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
                .font(.caption)

            TextField("Search…", text: Binding(get: { navigator.searchQuery }, set: navigator.setQuery))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFieldFocused)
                .onSubmit {
                    navigator.nextMatch()
                }

            if navigator.isSearching {
                ProgressView().controlSize(.small)
            } else if navigator.matchCount > 0, let idx = navigator.selectedMatchIndex {
                Text("\(idx + 1) of \(navigator.matchCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            } else if !navigator.searchQuery.isEmpty {
                Text("No Results")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 2) {
                Button(action: { navigator.previousMatch() }) {
                    Image(systemName: "chevron.up")
                        .font(.caption2.bold())
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [.shift])
                .disabled(navigator.isSearching || navigator.matchCount == 0)

                Button(action: { navigator.nextMatch() }) {
                    Image(systemName: "chevron.down")
                        .font(.caption2.bold())
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .disabled(navigator.isSearching || navigator.matchCount == 0)
            }

            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: Color.black.opacity(0.12), radius: 7, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
        )
        .frame(minWidth: 300, maxWidth: 340, minHeight: 36, maxHeight: 38)
        .onExitCommand(perform: onClose)
        .onAppear {
            isFieldFocused = true
            navigator.refreshSearch()
        }
        .onChange(of: navigator.focusRequest) { _, _ in isFieldFocused = true }
    }
}
