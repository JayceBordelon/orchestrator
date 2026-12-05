import AppKit
import OrchestratorCore
import SwiftUI

/// Which icon theme the tree uses, the themes there are to choose, and the search of Open
/// VSX for more. One for the whole app, so every project window shows the same icons.
@MainActor
final class IconThemeStore: ObservableObject {
    /// What can be chosen: the theme built in, our own simple icons, or one installed.
    enum Choice: Equatable, Hashable {
        case material
        case simple
        case installed(String, theme: String)

        var key: String {
            switch self {
            case .material: "material"
            case .simple: "simple"
            case let .installed(id, theme): "\(id)/\(theme)"
            }
        }

        init(key: String) {
            switch key {
            case "material", "": self = .material
            case "simple": self = .simple
            default:
                let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                self = parts.count == 2 ? .installed(parts[0], theme: parts[1]) : .material
            }
        }
    }

    enum Search: Equatable {
        case idle
        case searching
        case found([OpenVSX.Hit])
        case failed(String)
    }

    static let defaultsKey = "fileIconTheme"
    nonisolated static let builtInName = "Material Icon Theme"
    nonisolated static let builtInVersion = "5.41.0"

    /// The one of the app. Tests make their own.
    static let shared = IconThemeStore()

    @Published private(set) var choice: Choice
    /// The theme drawn, nil for our own icons or while it is read.
    @Published private(set) var theme: IconTheme?
    /// Counts every theme that comes, so rows know to draw again.
    @Published private(set) var generation = 0
    @Published private(set) var installed: [InstalledIcons] = []
    @Published private(set) var notice: String?
    @Published private(set) var search: Search = .idle
    @Published private(set) var installing: Set<String> = []
    /// Why an install failed, by the extension's id, said in its own row (UX-36).
    @Published private(set) var failed: [String: String] = [:]
    /// The extensions' own pictures, for their rows in the results (UX-37).
    @Published private(set) var pictures: [String: NSImage] = [:]
    private var picturing = Set<String>()

    let defaults: UserDefaults
    let library: IconThemeLibrary
    let registry: OpenVSX
    private var searchTask: Task<Void, Never>?
    private var loading = 0

    init(defaults: UserDefaults = .standard, library: IconThemeLibrary? = nil, transport: OpenVSXTransport = OpenVSXNetwork()) {
        self.defaults = defaults
        self.library = library ?? IconThemeLibrary(folder: MessageFile.directory(environment: ProcessInfo.processInfo.environment).appendingPathComponent("icon-themes"))
        registry = OpenVSX(transport: transport)
        choice = Choice(key: defaults.string(forKey: Self.defaultsKey) ?? "")
        installed = self.library.installed()
        load()
    }

    /// Where the built in theme lies: in the app's Resources, or in the sources.
    nonisolated static let builtInRoot: URL? = {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("icon-themes/material-icon-theme"),
           fm.fileExists(atPath: bundled.appendingPathComponent("dist/material-icons.json").path) {
            return bundled
        }
        let vendor = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("vendor/material-icon-theme")
        return fm.fileExists(atPath: vendor.appendingPathComponent("dist/material-icons.json").path) ? vendor : nil
    }()

    nonisolated static func loadBuiltIn() throws -> IconTheme {
        guard let root = builtInRoot else { throw IconTheme.Failure.unreadable(builtInName) }
        return try IconTheme.load(file: root.appendingPathComponent("dist/material-icons.json"), root: root)
    }

    /// Kept for pictures and tests: the built in theme read once.
    nonisolated(unsafe) private static var builtInCache: IconTheme?

    func choose(_ next: Choice) {
        choice = next
        defaults.set(next.key, forKey: Self.defaultsKey)
        notice = nil
        load()
    }

    /// Reads the chosen theme away from the main thread. Where it fails, the built in one
    /// is drawn and a quiet notice says why.
    private func load() {
        loading += 1
        let ticket = loading
        let choice = choice, library = library, installed = installed
        if choice == .simple {
            set(nil, ticket: ticket)
            return
        }
        Task { [weak self] in
            let result: (IconTheme?, String?) = await Task.detached(priority: .userInitiated) {
                func builtIn() -> IconTheme? {
                    if let cached = IconThemeStore.builtInCache { return cached }
                    let found = try? IconThemeStore.loadBuiltIn()
                    IconThemeStore.builtInCache = found
                    return found
                }
                switch choice {
                case .simple: return (nil, nil)
                case .material: return (builtIn(), nil)
                case let .installed(id, theme):
                    guard let icons = installed.first(where: { $0.id == id }) else {
                        return (builtIn(), "The icon theme \(id) is not installed any more, so the built in icons are shown.")
                    }
                    do { return (try library.load(icons, theme: theme), nil) } catch {
                        return (builtIn(), "The icon theme \(icons.title) could not be read, so the built in icons are shown.")
                    }
                }
            }.value
            self?.set(result.0, ticket: ticket, notice: result.1)
        }
    }

    private func set(_ theme: IconTheme?, ticket: Int, notice: String? = nil) {
        guard ticket == loading else { return }
        self.theme = theme
        self.notice = notice
        generation += 1
    }

    /// Tests and pictures wait until the theme is read.
    var isLoading: Bool { theme == nil && choice != .simple }

    /// Themes read for the previews in Settings, by their choice's key.
    @Published private(set) var previews: [String: IconTheme] = [:]
    private var previewing = Set<String>()

    /// A theme for a preview. Nil the first time, while it is read away from the main thread.
    func preview(_ choice: Choice) -> IconTheme? {
        if choice == self.choice, let theme { return theme }
        if let found = previews[choice.key] { return found }
        guard previewing.insert(choice.key).inserted else { return nil }
        let library = library, installed = installed
        Task { [weak self] in
            let found: IconTheme? = await Task.detached(priority: .utility) {
                switch choice {
                case .simple: return nil
                case .material: return try? IconThemeStore.loadBuiltIn()
                case let .installed(id, theme):
                    guard let icons = installed.first(where: { $0.id == id }) else { return nil }
                    return try? library.load(icons, theme: theme)
                }
            }.value
            self?.previewing.remove(choice.key)
            if let found { self?.previews[choice.key] = found }
        }
        return nil
    }

    // MARK: Open VSX

    /// Searches Open VSX for icon themes, a moment after he stops typing.
    func find(_ query: String) {
        searchTask?.cancel()
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            search = .idle
            return
        }
        search = .searching
        let registry = registry
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            do {
                let hits = try await registry.searchIconThemes(words)
                guard !Task.isCancelled else { return }
                self?.search = .found(hits)
            } catch {
                guard !Task.isCancelled else { return }
                self?.search = .failed("Open VSX could not be reached. Try again in a moment.")
            }
        }
    }

    /// Downloads, checks and installs one, and chooses its first theme.
    func install(_ hit: OpenVSX.Hit) {
        guard !installing.contains(hit.id) else { return }
        installing.insert(hit.id)
        failed[hit.id] = nil
        let registry = registry, library = library
        Task { [weak self] in
            do {
                let vsix = try await registry.download(hit)
                let record = try await Task.detached { try library.install(vsix: vsix, hit: hit) }.value
                self?.installed = library.installed()
                self?.installing.remove(hit.id)
                if let first = record.themes.first { self?.choose(.installed(record.id, theme: first.id)) }
            } catch {
                self?.installing.remove(hit.id)
                self?.failed[hit.id] = Self.words(error, hit.title)
            }
        }
    }

    /// Installs from the bytes of a .vsix already at hand (pictures, and tests).
    func install(vsix: Data, as hit: OpenVSX.Hit) throws {
        let record = try library.install(vsix: vsix, hit: hit)
        installed = library.installed()
        if let first = record.themes.first { choose(.installed(record.id, theme: first.id)) }
    }

    func remove(_ id: String) {
        try? library.remove(id)
        previews = previews.filter { !$0.key.hasPrefix(id + "/") }
        installed = library.installed()
        if case let .installed(chosen, _) = choice, chosen == id { choose(.material) }
    }

    /// What went wrong and what he can do, said in the row he pressed.
    static func words(_ error: Error, _ title: String) -> String {
        switch error {
        case OpenVSX.Failure.noIconTheme: "\(title) brings no file icon theme that can be read. Choose another theme."
        case OpenVSX.Failure.checksum: "The download did not match the checksum Open VSX gives, so nothing was installed. Try again."
        case is SafeZip.Failure: "The package could not be unpacked safely, so nothing was installed. Choose another theme."
        default: "Open VSX could not be reached, so nothing was installed. Try again."
        }
    }

    /// Fetches a result's own picture once, small and away from the main thread.
    func picture(_ hit: OpenVSX.Hit) -> NSImage? {
        if let found = pictures[hit.id] { return found }
        guard hit.files?.icon != nil, picturing.insert(hit.id).inserted else { return nil }
        let registry = registry
        Task { [weak self] in
            guard let data = await registry.picture(hit),
                  let image = NSImage(data: data),
                  let drawn = ThemeIconCache.rasterize(image, side: 28, pixels: 2) else { return }
            self?.pictures[hit.id] = drawn
        }
        return nil
    }

    // MARK: Lookup

    /// The variant of a theme for the look of the window.
    static func variant(dark: Bool, contrast: Bool) -> IconTheme.Variant {
        contrast ? .highContrast : (dark ? .dark : .light)
    }
}

/// Each picture of a theme drawn once per size and look, then kept.
@MainActor
enum ThemeIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2000
        return cache
    }()
    private static var missing = Set<String>()

    /// The picture at `side` points, drawn at `pixels` per point. Nil where it can not be read.
    static func image(_ url: URL, side: CGFloat, pixels: CGFloat = 2) -> NSImage? {
        let key = "\(url.path)@\(side)@\(pixels)"
        if let found = cache.object(forKey: key as NSString) { return found }
        if missing.contains(key) { return nil }
        guard let source = NSImage(contentsOf: url), let drawn = rasterize(source, side: side, pixels: pixels) else {
            missing.insert(key)
            return nil
        }
        cache.setObject(drawn, forKey: key as NSString)
        return drawn
    }

    static func rasterize(_ source: NSImage, side: CGFloat, pixels: CGFloat) -> NSImage? {
        let width = Int((side * pixels).rounded())
        guard width > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: width, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        // Kept square and whole, as VS Code draws a theme's picture.
        let size = source.size.width > 0 && source.size.height > 0 ? source.size : NSSize(width: side, height: side)
        let fit = min(side / size.width, side / size.height)
        let drawn = NSSize(width: size.width * fit, height: size.height * fit)
        source.draw(in: NSRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2, width: drawn.width, height: drawn.height),
                    from: .zero, operation: .sourceOver, fraction: 1)
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }
}

/// A theme's picture in a row.
struct ThemedIconView: View {
    let url: URL
    let scale: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let side = Tree.icon * scale
        Group {
            if let image = ThemeIconCache.image(url, side: side, pixels: max(displayScale, 2)) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Theme.clear
            }
        }
        .frame(width: side, height: side)
    }
}
