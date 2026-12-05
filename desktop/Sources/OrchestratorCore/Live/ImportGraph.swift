import Foundation

/// Which source file imports which, inside one app's folder, read with patterns (no
/// compiler). It answers "which files use this one", so a component can be traced to
/// the route that renders it. Bounded: so many files, so many bytes each.
public final class ImportGraph {
    public let root: URL
    static let extensions = ["tsx", "ts", "jsx", "js", "mjs", "cjs", "vue", "svelte", "astro", "mdx", "md", "css", "scss", "sass", "less"]
    static let filesMost = 6000
    static let bytesMost = 256 * 1024

    /// Each file's imports, resolved to files of the folder (canonical paths).
    private(set) var imports: [String: Set<String>] = [:]
    private var importers: [String: Set<String>] = [:]
    /// The text of each file as it was last read, so a change can say what is new.
    private var texts: [String: String] = [:]
    private var aliases: [(String, URL)] = []
    private var built = false

    public init(root: URL) {
        self.root = root.resolvingSymlinksInPath()
    }

    /// The files that import `file`, directly.
    public func importers(of file: URL) -> Set<String> {
        buildIfNeeded()
        return importers[Self.key(file)] ?? []
    }

    /// The files that `file` imports, directly.
    public func imports(of file: URL) -> Set<String> {
        buildIfNeeded()
        return imports[Self.key(file)] ?? []
    }

    /// Reads the folder now, so the text of a file before its first change is known.
    public func warm() { buildIfNeeded() }

    /// The text of a file as it was last read, before a change that is not read yet.
    public func text(of file: URL) -> String? {
        buildIfNeeded()
        return texts[Self.key(file)]
    }

    /// Reads one file again after it changed.
    public func update(_ file: URL) {
        guard built else { return }
        let key = Self.key(file)
        for old in imports[key] ?? [] { importers[old]?.remove(key) }
        imports[key] = nil
        texts[key] = nil
        if FileManager.default.fileExists(atPath: key) { read(key) }
    }

    /// The nearest files, by importers, for which `isTarget` holds, at most `depth`
    /// steps away, the nearest first.
    public func nearest(from file: URL, depth: Int = 5, where isTarget: (String) -> Bool) -> [String] {
        buildIfNeeded()
        var seen: Set<String> = [Self.key(file)]
        var level = [Self.key(file)]
        for _ in 0..<depth {
            var next: [String] = []
            for item in level {
                for importer in (importers[item] ?? []).sorted() where seen.insert(importer).inserted { next.append(importer) }
            }
            let hits = next.filter(isTarget)
            if !hits.isEmpty { return hits }
            if next.isEmpty { break }
            level = next
        }
        return []
    }

    static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private func buildIfNeeded() {
        guard !built else { return }
        built = true
        aliases = Self.aliases(root)
        var count = 0
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            if StackDetector.skipped.contains(url.lastPathComponent) {
                enumerator?.skipDescendants()
                continue
            }
            guard Self.extensions.contains(url.pathExtension.lowercased()) else { continue }
            read(Self.key(url))
            count += 1
            if count >= Self.filesMost { break }
        }
    }

    private func read(_ path: String) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: Self.bytesMost)) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        texts[path] = text
        let from = URL(fileURLWithPath: path)
        var found = Set<String>()
        for specifier in Self.specifiers(text) {
            if let file = resolve(specifier, from: from) { found.insert(file) }
        }
        imports[path] = found
        for item in found { importers[item, default: []].insert(path) }
    }

    /// What a file names in import, export from, dynamic import, require and CSS @import.
    static func specifiers(_ text: String) -> [String] {
        let patterns = [
            #"(?:import|export)\s+(?:type\s+)?(?:[\w*{}\s,$]+?\s+from\s+)?["']([^"'\n]+)["']"#, #"import\(\s*["']([^"'\n]+)["']\s*\)"#,
            #"require\(\s*["']([^"'\n]+)["']\s*\)"#, #"@import\s+(?:url\()?["']([^"'\n]+)["']"#,
        ]
        var out: [String] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { out.append(String(text[range])) }
            }
        }
        return out
    }

    /// The file a specifier names, nil for a package.
    func resolve(_ specifier: String, from file: URL) -> String? {
        var base: URL?
        if specifier.hasPrefix("./") || specifier.hasPrefix("../") {
            base = file.deletingLastPathComponent().appendingPathComponent(specifier)
        } else if specifier.hasPrefix("/") {
            base = root.appendingPathComponent(String(specifier.dropFirst()))
        } else {
            for (prefix, target) in aliases where specifier.hasPrefix(prefix) {
                base = target.appendingPathComponent(String(specifier.dropFirst(prefix.count)))
                break
            }
        }
        guard let base else { return nil }
        let clean = base.standardizedFileURL
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        if fm.fileExists(atPath: clean.path, isDirectory: &isFolder), !isFolder.boolValue { return Self.key(clean) }
        // `./x.js` written for a file that is `x.ts`.
        let stem = ["js", "jsx", "mjs"].contains(clean.pathExtension) ? clean.deletingPathExtension() : clean
        for ext in ["tsx", "ts", "jsx", "js", "vue", "svelte", "astro", "mdx", "css", "scss"] {
            let candidate = stem.appendingPathExtension(ext)
            if fm.fileExists(atPath: candidate.path) { return Self.key(candidate) }
        }
        for ext in ["tsx", "ts", "jsx", "js"] {
            let candidate = clean.appendingPathComponent("index.\(ext)")
            if fm.fileExists(atPath: candidate.path) { return Self.key(candidate) }
        }
        return nil
    }

    /// Aliases of tsconfig or jsconfig `paths` (the `x/*` shape), and the usual ones.
    static func aliases(_ root: URL) -> [(String, URL)] {
        var found: [(String, URL)] = []
        for name in ["tsconfig.json", "jsconfig.json", "tsconfig.app.json"] {
            guard let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) else { continue }
            // tsconfig has comments and trailing commas: take only the paths object.
            guard let regex = try? NSRegularExpression(pattern: #""([^"]+)\*"\s*:\s*\[\s*"([^"]+)\*""#) else { continue }
            var baseURL = root
            if let range = text.range(of: #""baseUrl"\s*:\s*"([^"]+)""#, options: .regularExpression) {
                let value = text[range].split(separator: "\"").dropFirst(2).first.map(String.init) ?? "."
                baseURL = root.appendingPathComponent(value)
            }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { continue }
                found.append((String(text[a]), baseURL.appendingPathComponent(String(text[b])).standardizedFileURL))
            }
        }
        let fm = FileManager.default
        let usual: [(String, String)] = [("@/", "src"), ("~/", "app"), ("~/", "src"), ("$lib/", "src/lib"), ("@/", "."), ("~/", ".")]
        for (prefix, folder) in usual where !found.contains(where: { $0.0 == prefix }) {
            let target = folder == "." ? root : root.appendingPathComponent(folder)
            if fm.fileExists(atPath: target.path) { found.append((prefix, target)) }
        }
        return found.sorted { $0.0.count > $1.0.count }
    }
}
