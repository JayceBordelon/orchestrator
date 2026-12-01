import AppKit
import OrchestratorCore
import SwiftUI

/// What was said earlier, in the window and not in one of its own.
struct SearchView: View {
    @ObservedObject var model: AppModel
    @Environment(\.textScale) private var scale
    @State private var query = ""
    @State private var search: LineSearch?
    @State private var result: (matches: [LineSearch.Match], count: Int) = ([], 0)
    @State private var copied: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.unit) {
                TextField("", text: $query)
                    .textFieldStyle(.plain)
                    .modifier(Prompt(text: "Search \(model.searchName)", isEmpty: query.isEmpty))
                    .font(TextStyle.field.font(scale))
                    .focused($focused)
                CloseButton("Close search") { model.closeSearch() }
            }
            .padding(2 * Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
            Fit(words, .small, color: Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2 * Theme.unit).padding(.bottom, Theme.unit)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(result.matches) { match in
                        Button { copy(match) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Fit(
                                    copied == match.line ? "Copied" : "\(match.line + 1)", .small,
                                    color: Theme.muted)
                                Fit(OrchestratorCore.Text.clean(match.text), .mono)
                            }
                            .padding(Theme.unit)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(Card())
                        }
                        .buttonStyle(.plain)
                        .help("Copy this line")
                    }
                }
                .padding(2 * Theme.unit)
            }
        }
        .task(id: model.searchText) {
            guard let text = model.searchText else { return }
            let built = await Task.detached { Self.built(text) }.value
            search = built
            find()
        }
        .onChange(of: query) { find() }
        .onAppear { focused = true }
        .onKeyPress(.escape) {
            model.closeSearch()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search \(model.searchName)")
    }

    private var words: String {
        if model.searchText == nil || search == nil { return "Reading" }
        if query.isEmpty {
            let count = search?.lines.count ?? 0
            return count == 1 ? "1 line" : "\(count) lines"
        }
        if result.count == 0 { return "Not found" }
        let shown = result.matches.count < result.count ? ", the newest \(result.matches.count) are shown" : ""
        return (result.count == 1 ? "1 line" : "\(result.count) lines") + shown
    }

    /// What is found, shown and copied has no secrets in it, and none can be found out.
    nonisolated static func built(_ text: String) -> LineSearch { LineSearch(Masked.text(text)) }

    private func find() { result = search?.find(query) ?? ([], 0) }

    private func copy(_ match: LineSearch.Match) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(match.text, forType: .string)
        copied = match.line
    }
}
