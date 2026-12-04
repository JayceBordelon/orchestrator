import AppKit
import SwiftUI

/// The soft colours of the tree's icons. Their values are in `Tokens.swift`.
enum FileTint: CaseIterable, Hashable {
    case apricot, cobalt, sky, butter, amber, sage, seafoam, lagoon, lilac, rose, brick, coral, cocoa, slate, stone

    /// Made once for every tint, so a row never makes a colour.
    private static let colors: [FileTint: Color] = Dictionary(uniqueKeysWithValues: allCases.map {
        ($0, Color(nsColor: Theme.dynamic($0.hex.light, $0.hex.dark)))
    })
    var color: Color { Self.colors[self] ?? Theme.muted }
}

/// What a file's icon shows: a symbol of the system, or a few letters, in a tint.
struct FileLook: Hashable {
    enum Glyph: Hashable {
        case symbol(String)
        case letters(String)
    }

    var glyph: Glyph
    var tint: FileTint

    static func symbol(_ name: String, _ tint: FileTint) -> FileLook { FileLook(glyph: .symbol(name), tint: tint) }
    static func letters(_ text: String, _ tint: FileTint) -> FileLook { FileLook(glyph: .letters(text), tint: tint) }
}

/// Which icon each file gets: first by its whole name, then as a test, then by its
/// extension, then as a dotfile, and a plain page for the rest.
enum FileIcons {
    static let fallback = FileLook.symbol("doc.fill", .stone)
    static let lock = FileLook.symbol("lock.fill", .stone)
    static let package = FileLook.symbol("shippingbox.fill", .brick)
    static let git = FileLook.symbol("arrow.triangle.branch", .coral)
    static let env = FileLook.symbol("key.fill", .butter)
    static let docker = FileLook.symbol("cube.fill", .sky)
    static let make = FileLook.symbol("hammer.fill", .cocoa)
    static let readme = FileLook.symbol("book.fill", .slate)
    static let license = FileLook.symbol("checkmark.seal.fill", .amber)
    static let test = FileLook.symbol("checkmark.circle.fill", .sage)
    static let config = FileLook.symbol("gearshape.fill", .stone)
    static let image = FileLook.symbol("photo.fill", .seafoam)

    /// Well known names, in lower case. They win over the extension.
    static let names: [String: FileLook] = [
        "package.json": package,
        "cargo.toml": .symbol("shippingbox.fill", .cocoa),
        "package.swift": .symbol("shippingbox.fill", .apricot),
        "go.mod": .symbol("shippingbox.fill", .sky),
        "go.sum": lock,
        "pyproject.toml": .symbol("shippingbox.fill", .cobalt),
        "requirements.txt": .symbol("shippingbox.fill", .cobalt),
        "gemfile": .symbol("shippingbox.fill", .brick),
        "package-lock.json": lock, "yarn.lock": lock, "pnpm-lock.yaml": lock, "bun.lockb": lock,
        "cargo.lock": lock, "gemfile.lock": lock, "poetry.lock": lock, "composer.lock": lock,
        "podfile.lock": lock, "package.resolved": lock, "flake.lock": lock, "uv.lock": lock,
        "dockerfile": docker, "containerfile": docker, ".dockerignore": docker,
        "docker-compose.yml": docker, "docker-compose.yaml": docker, "compose.yml": docker, "compose.yaml": docker,
        "makefile": make, "gnumakefile": make, "justfile": make, "rakefile": make, "cmakelists.txt": make,
        "readme": readme, "readme.md": readme, "readme.txt": readme, "readme.rst": readme,
        "license": license, "license.md": license, "license.txt": license, "licence": license, "copying": license,
        ".gitignore": git, ".gitattributes": git, ".gitmodules": git, ".gitkeep": git,
        ".env": env, ".envrc": env,
        "tsconfig.json": .symbol("curlybraces", .cobalt), "jsconfig.json": .symbol("curlybraces", .butter),
        ".editorconfig": config, ".prettierrc": config, ".npmrc": config, ".nvmrc": config,
    ]

    /// Extensions, in lower case.
    static let extensions: [String: FileLook] = [
        "swift": .symbol("swift", .apricot),
        "ts": .letters("TS", .cobalt), "mts": .letters("TS", .cobalt), "cts": .letters("TS", .cobalt),
        "tsx": .symbol("atom", .cobalt),
        "js": .letters("JS", .butter), "mjs": .letters("JS", .butter), "cjs": .letters("JS", .butter),
        "jsx": .symbol("atom", .butter),
        "json": .symbol("curlybraces", .amber), "jsonc": .symbol("curlybraces", .amber), "json5": .symbol("curlybraces", .amber),
        "md": .symbol("text.alignleft", .slate), "mdx": .symbol("text.alignleft", .slate), "markdown": .symbol("text.alignleft", .slate),
        "rs": .letters("RS", .cocoa),
        "py": .letters("PY", .cobalt),
        "go": .letters("GO", .sky),
        "rb": .letters("RB", .brick),
        "java": .letters("JV", .coral), "kt": .letters("KT", .lilac),
        "c": .letters("C", .slate), "h": .letters("H", .slate),
        "cpp": .letters("C+", .cobalt), "cc": .letters("C+", .cobalt), "hpp": .letters("H+", .cobalt),
        "m": .letters("M", .slate), "php": .letters("PHP", .lilac), "lua": .letters("LUA", .cobalt),
        "html": .symbol("chevron.left.forwardslash.chevron.right", .coral), "htm": .symbol("chevron.left.forwardslash.chevron.right", .coral),
        "xml": .symbol("chevron.left.forwardslash.chevron.right", .stone), "plist": .symbol("chevron.left.forwardslash.chevron.right", .stone),
        "vue": .symbol("chevron.left.forwardslash.chevron.right", .sage), "svelte": .symbol("chevron.left.forwardslash.chevron.right", .coral),
        "css": .symbol("paintbrush.fill", .lilac),
        "scss": .symbol("paintbrush.pointed.fill", .rose), "sass": .symbol("paintbrush.pointed.fill", .rose), "less": .symbol("paintbrush.pointed.fill", .rose),
        "yml": .symbol("list.bullet.indent", .lilac), "yaml": .symbol("list.bullet.indent", .lilac),
        "toml": .symbol("slider.horizontal.3", .cocoa),
        "ini": config, "conf": config, "cfg": config, "xcconfig": config, "properties": config,
        "sh": .symbol("terminal.fill", .sage), "zsh": .symbol("terminal.fill", .sage), "bash": .symbol("terminal.fill", .sage),
        "fish": .symbol("terminal.fill", .sage), "command": .symbol("terminal.fill", .sage), "ps1": .symbol("terminal.fill", .cobalt),
        "sql": .symbol("cylinder.split.1x2.fill", .lagoon), "sqlite": .symbol("cylinder.split.1x2.fill", .lagoon), "db": .symbol("cylinder.split.1x2.fill", .lagoon),
        "png": image, "jpg": image, "jpeg": image, "gif": image, "webp": image, "heic": image,
        "bmp": image, "tif": image, "tiff": image, "ico": image, "icns": image, "avif": image,
        "svg": .symbol("scribble", .amber),
        "pdf": .symbol("doc.richtext.fill", .brick),
        "txt": .symbol("doc.plaintext.fill", .stone), "log": .symbol("doc.plaintext.fill", .stone), "rtf": .symbol("doc.plaintext.fill", .stone),
        "csv": .symbol("tablecells.fill", .sage), "tsv": .symbol("tablecells.fill", .sage),
        "lock": lock,
        "env": env,
        "mp4": .symbol("film.fill", .rose), "mov": .symbol("film.fill", .rose), "webm": .symbol("film.fill", .rose),
        "mp3": .symbol("waveform", .rose), "wav": .symbol("waveform", .rose), "m4a": .symbol("waveform", .rose),
        "zip": .symbol("archivebox.fill", .cocoa), "tar": .symbol("archivebox.fill", .cocoa), "gz": .symbol("archivebox.fill", .cocoa),
        "tgz": .symbol("archivebox.fill", .cocoa), "dmg": .symbol("archivebox.fill", .cocoa),
        "ttf": .symbol("textformat", .slate), "otf": .symbol("textformat", .slate), "woff": .symbol("textformat", .slate), "woff2": .symbol("textformat", .slate),
        "ipynb": .letters("NB", .amber),
        "wasm": .letters("WA", .lilac),
    ]

    /// The icon of a file by its name. Pure, and cheap: a few string looks.
    static func look(for name: String) -> FileLook {
        let lower = name.lowercased()
        if let known = names[lower] { return known }
        if lower.hasPrefix(".env.") { return env }
        if lower.hasPrefix("dockerfile.") || lower.hasSuffix(".dockerfile") { return docker }
        if isTest(lower) { return test }
        let dot = lower.lastIndex(of: ".")
        if let dot, dot != lower.startIndex, let known = extensions[String(lower[lower.index(after: dot)...])] { return known }
        if lower.hasPrefix(".") { return config }
        return fallback
    }

    /// Tests by the names their tools give them.
    static func isTest(_ lower: String) -> Bool {
        for mark in [".test.", ".spec."] where lower.contains(mark) { return true }
        if lower.hasSuffix("tests.swift") || lower.hasSuffix("test.swift") || lower.hasSuffix("_test.go") || lower.hasSuffix("_test.py") || lower.hasSuffix("_test.rs") { return true }
        return lower.hasPrefix("test_") && lower.hasSuffix(".py")
    }

    /// Looks already found, by name. A tree shows the same names again and again.
    @MainActor private static var cache: [String: FileLook] = [:]

    @MainActor static func cached(_ name: String) -> FileLook {
        if let found = cache[name] { return found }
        let found = look(for: name)
        if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
        cache[name] = found
        return found
    }
}

/// A file's icon: its glyph in its tint on a soft tile of the same tint.
struct FileIconView: View {
    let look: FileLook
    let scale: CGFloat

    var body: some View {
        let side = Tree.icon * scale
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.28, style: .continuous).fill(look.tint.color.opacity(0.16))
            switch look.glyph {
            case let .symbol(name):
                Image(systemName: name).font(Tree.glyph(side * 0.56))
                    .symbolRenderingMode(.monochrome)
            case let .letters(text):
                SwiftUI.Text(text).font(Tree.letters(side * (text.count > 2 ? 0.38 : 0.47)))
                    .kerning(-0.2)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .foregroundStyle(look.tint.color)
        .frame(width: side, height: side)
    }
}

/// A folder drawn soft and round. Its front tips forward as it opens, so the folder
/// itself says whether it is open.
struct FolderIconView: View {
    let isOpen: Bool
    let scale: CGFloat

    static let front = Color(nsColor: Tree.folderFront)
    static let back = Color(nsColor: Tree.folderBack)
    static let paper = Color(nsColor: Tree.folderPaper)

    var body: some View {
        let side = Tree.icon * scale
        FolderShape(part: .back, open: isOpen ? 1 : 0).fill(Self.back)
            .overlay { FolderShape(part: .paper, open: isOpen ? 1 : 0).fill(Self.paper) }
            .overlay { FolderShape(part: .front, open: isOpen ? 1 : 0).fill(Self.front) }
            .frame(width: side + 1, height: side)
            .eased(Stage.Motion.panel, value: isOpen)
    }
}

/// The two parts of the folder. `open` goes from 0, closed, to 1, open.
struct FolderShape: Shape {
    enum Part { case back, paper, front }
    let part: Part
    var open: CGFloat

    var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, r = w * 0.14
        let top = rect.minY + h * 0.14, bottom = rect.minY + h * 0.9
        switch part {
        case .back:
            // The body with its tab on the left.
            var path = Path()
            let tabRight = rect.minX + w * 0.44, tabTop = top, bodyTop = top + h * 0.13
            path.move(to: CGPoint(x: rect.minX, y: bottom - r))
            path.addLine(to: CGPoint(x: rect.minX, y: tabTop + r))
            path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: tabTop), control: CGPoint(x: rect.minX, y: tabTop))
            path.addLine(to: CGPoint(x: tabRight - r * 0.6, y: tabTop))
            path.addQuadCurve(to: CGPoint(x: tabRight + r * 0.6, y: bodyTop), control: CGPoint(x: tabRight + r * 0.2, y: tabTop))
            path.addLine(to: CGPoint(x: rect.maxX - r, y: bodyTop))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: bodyTop + r), control: CGPoint(x: rect.maxX, y: bodyTop))
            path.addLine(to: CGPoint(x: rect.maxX, y: bottom - r))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: bottom), control: CGPoint(x: rect.maxX, y: bottom))
            path.addLine(to: CGPoint(x: rect.minX + r, y: bottom))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: bottom - r), control: CGPoint(x: rect.minX, y: bottom))
            path.closeSubpath()
            return path
        case .paper:
            // Down in the folder while it is closed, it rises as the folder opens.
            let sheetTop = top + h * (0.62 - 0.44 * open)
            return Path(roundedRect: CGRect(x: rect.minX + w * 0.2, y: sheetTop, width: w * 0.62, height: bottom - sheetTop - h * 0.08),
                        cornerRadius: r * 0.7, style: .continuous)
        case .front:
            // Closed it covers the body under the tab. Open its top comes down and forward.
            let frontTop = top + h * (0.28 + 0.2 * open)
            let lean = w * 0.2 * open
            let shrink = w * 0.04 * open
            let a = CGPoint(x: rect.minX + lean + shrink, y: frontTop)
            let b = CGPoint(x: rect.maxX + lean * 0.35, y: frontTop)
            let c = CGPoint(x: rect.maxX - shrink, y: bottom)
            let d = CGPoint(x: rect.minX, y: bottom)
            var path = Path()
            path.move(to: CGPoint(x: a.x + r, y: a.y))
            path.addLine(to: CGPoint(x: b.x - r, y: b.y))
            path.addQuadCurve(to: CGPoint(x: b.x - r * 0.2 * (1 + open), y: b.y + r), control: b)
            path.addLine(to: CGPoint(x: c.x, y: c.y - r))
            path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
            path.addLine(to: CGPoint(x: d.x + r, y: d.y))
            path.addQuadCurve(to: CGPoint(x: d.x, y: d.y - r), control: d)
            path.addLine(to: CGPoint(x: a.x - (a.x - d.x) * r / max(d.y - a.y, 1), y: a.y + r))
            path.addQuadCurve(to: CGPoint(x: a.x + r, y: a.y), control: a)
            path.closeSubpath()
            return path
        }
    }
}
