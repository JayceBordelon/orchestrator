import AppKit
import OrchestratorCore
import SwiftUI

/// The part of Settings where he chooses the tree's icon theme, and finds and installs more
/// from Open VSX.
struct FileIconsSettings: View {
    @ObservedObject var store: IconThemeStore
    @State private var query = ""
    @FocusState private var focused: Bool
    @Environment(\.textScale) private var scale
    @Environment(\.surfaces) private var surfaces

    /// The files every preview shows.
    static let samples = ["App.swift", "index.ts", "package.json", "README.md", "styles.css", "Dockerfile"]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.unit) {
            VStack(alignment: .leading, spacing: 2) {
                Fit("File icons", .title).accessibilityAddTraits(.isHeader)
                Fit("The icons of the files and folders in a project's tree.", .small, color: Theme.muted)
            }
            .padding(.top, Theme.unit)
            choice(.material, title: IconThemeStore.builtInName, note: "Built in")
            choice(.simple, title: "Simple", note: "Orchestrator's own soft icons")
            ForEach(store.installed) { icons in
                ForEach(icons.themes, id: \.id) { theme in
                    choice(.installed(icons.id, theme: theme.id), title: theme.label,
                           note: "\(icons.title) \(icons.version), from Open VSX", removes: icons.id)
                }
            }
            if let notice = store.notice { Fit(notice, .small, color: Theme.muted).probe("icons-notice") }

            VStack(alignment: .leading, spacing: 2) {
                Fit("More from Open VSX", .title).accessibilityAddTraits(.isHeader)
                Fit("Any VS Code file icon theme. Only open-vsx.org is searched.", .small, color: Theme.muted)
            }
            .padding(.top, Theme.unit)
            field
            results
            Fit("\(IconThemeStore.builtInName) \(IconThemeStore.builtInVersion) by Philipp Kief and contributors, MIT license.",
                .small, color: Theme.muted)
                .padding(.top, Theme.unit)
        }
        .probe("file-icons")
    }

    private var field: some View {
        TextField("", text: $query)
            .textFieldStyle(.plain)
            .modifier(Prompt(text: "Find an icon theme", isEmpty: query.isEmpty))
            .font(TextStyle.field.font(scale))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field).fill(surfaces.isSolid ? Theme.panel : Theme.inset))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field)
                .strokeBorder(focused ? Theme.accent : Theme.line, lineWidth: Theme.Stroke.rim))
            .focused($focused)
            .onChange(of: query) { _, words in store.find(words) }
            .accessibilityLabel("Find an icon theme on Open VSX")
            .probe("icons-find")
    }

    @ViewBuilder private var results: some View {
        switch store.search {
        case .idle:
            EmptyView()
        case .searching:
            Fit("Looking on Open VSX", .small, color: Theme.muted)
        case let .failed(why):
            Fit(why, .small, color: Theme.muted)
        case let .found(hits) where hits.isEmpty:
            Fit("No icon theme has these words.", .small, color: Theme.muted)
        case let .found(hits):
            ForEach(hits) { hit in found(hit) }
        }
    }

    private func found(_ hit: OpenVSX.Hit) -> some View {
        let isInstalled = store.installed.contains { $0.id == hit.id && $0.version == (hit.version ?? $0.version) }
        let isInstalling = store.installing.contains(hit.id)
        return HStack(alignment: .top, spacing: 1.5 * Theme.unit) {
            VStack(alignment: .leading, spacing: 2) {
                Fit(hit.title)
                Fit([hit.namespace, hit.version, hit.downloadCount.map { "\($0.formatted()) downloads" }].compactMap { $0 }.joined(separator: " · "),
                    .small, color: Theme.muted)
                if let words = hit.description { Fit(words, .small, color: Theme.muted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(isInstalled ? "Installed" : isInstalling ? "Installing" : "Install") { store.install(hit) }
                .disabled(isInstalled || isInstalling)
                .accessibilityLabel(isInstalled ? "\(hit.title) is installed" : "Install \(hit.title)")
        }
        .padding(1.5 * Theme.unit)
        .modifier(Card())
        .accessibilityElement(children: .contain)
        .probe("icons-hit")
    }

    private func choice(_ choice: IconThemeStore.Choice, title: String, note: String, removes: String? = nil) -> some View {
        let isOn = store.choice == choice
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
        return HStack(spacing: 1.5 * Theme.unit) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(TextStyle.glyph.font(scale)).foregroundStyle(isOn ? Theme.accent : Theme.muted)
            VStack(alignment: .leading, spacing: 2) {
                Fit(title)
                Fit(note, .small, color: Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // At large text the row is full and the names say enough.
            if scale <= 1.25 { IconPreview(store: store, choice: choice) }
            if let removes {
                Button("Remove") { store.remove(removes) }.accessibilityLabel("Remove \(title)")
            }
        }
        .padding(1.5 * Theme.unit)
        .modifier(Card())
        .overlay { if isOn { shape.strokeBorder(Theme.accent, lineWidth: Theme.Stroke.accent) } }
        .contentShape(shape)
        .onTapGesture { store.choose(choice) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { store.choose(choice) }
        .probe("icons-choice")
    }
}

/// A few icons of a theme side by side: a folder closed and open, and some files.
struct IconPreview: View {
    @ObservedObject var store: IconThemeStore
    let choice: IconThemeStore.Choice
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let variant = IconThemeStore.variant(dark: scheme == .dark, contrast: contrast == .increased)
        HStack(spacing: 6) {
            if choice == .simple {
                FolderIconView(isOpen: false, scale: 1)
                FolderIconView(isOpen: true, scale: 1)
                ForEach(FileIconsSettings.samples, id: \.self) { FileIconView(look: FileIcons.cached($0), scale: 1) }
            } else if let theme = store.preview(choice) {
                ForEach(Array(Self.pictures(theme, variant).enumerated()), id: \.offset) { ThemedIconView(url: $0.element, scale: 1) }
            }
        }
        .accessibilityHidden(true)
    }

    static func pictures(_ theme: IconTheme, _ variant: IconTheme.Variant) -> [URL] {
        [theme.folder("src", open: false, variant: variant), theme.folder("src", open: true, variant: variant)].compactMap { $0 }
            + FileIconsSettings.samples.compactMap { theme.file($0, variant: variant) }
    }
}
