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
        let failure = store.failed[hit.id]
        return HStack(alignment: .top, spacing: 1.5 * Theme.unit) {
            // The extension's own picture, as Open VSX shows it, so a theme is seen before it is installed.
            ResultPicture(image: store.picture(hit), scale: scale)
            VStack(alignment: .leading, spacing: 2) {
                Fit(hit.title)
                Fit(Self.facts(hit), .small, color: Theme.muted)
                if let words = hit.description { Fit(words, .small, color: Theme.muted) }
                if let failure {
                    // Said where he pressed, with the way on.
                    HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                        Fit(failure, .small, color: Color(nsColor: Theme.warmNS))
                        Button("Try again") { store.install(hit) }
                            .buttonStyle(.link)
                            .font(TextStyle.small.font(scale))
                            .accessibilityLabel("Try to install \(hit.title) again")
                    }
                    .padding(.top, 2)
                    .probe("icons-failed")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInstalled {
                // A plain mark in the accent, not a button that can not be pressed.
                Label("Installed", systemImage: "checkmark")
                    .font(TextStyle.small.font(scale).weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .accessibilityLabel("\(hit.title) is installed")
                    .probe("icons-installed")
            } else if isInstalling {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Fit("Installing", .small, color: Theme.muted, whole: true)
                }
                .fixedSize()
            } else {
                Button("Install") { store.install(hit) }
                    .accessibilityLabel("Install \(hit.title)")
            }
        }
        .padding(1.5 * Theme.unit)
        .modifier(Card())
        .accessibilityElement(children: .contain)
        .probe("icons-hit")
    }

    /// Who made it, its version and how many took it, each kept whole on its line: a
    /// count never breaks inside its number (UX-35), and a large one is said short.
    static func facts(_ hit: OpenVSX.Hit) -> String {
        let count = hit.downloadCount.map { n in
            (n >= 10_000 ? n.formatted(.number.notation(.compactName).precision(.significantDigits(2))) : n.formatted()) + " downloads"
        }
        return [hit.namespace, hit.version, count].compactMap { $0 }
            .map { $0.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: ",", with: ",\u{2060}") }
            .joined(separator: "\u{00A0}· ")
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

/// A found extension's picture, or a quiet tile while it comes or where it has none.
struct ResultPicture: View {
    let image: NSImage?
    let scale: CGFloat

    var body: some View {
        let side = 28 * min(max(scale, 1), 1.4)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).transition(.opacity)
            } else {
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous).fill(Theme.button)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .accessibilityHidden(true)
    }
}
