import Foundation

/// Where a changed file shows in the app.
public enum LiveRoute: Equatable, Sendable {
    /// One page, which can be gone to.
    case path(String)
    /// A page with parameters (`/blog/[slug]`), gone to only where the preview already is
    /// on a page of that shape.
    case pattern(String)
    /// Everything under a path (a layout): the preview stays where it is when it is
    /// inside, else goes to the path when that has no parameters.
    case section(String)
    /// Every page (a root layout, global styles): the preview stays where it is.
    case anywhere
    /// Not part of what the browser shows (a backend route, a config file).
    case none

    /// The path the preview goes to, given where it is now. Nil means stay.
    public func target(from current: String?) -> String? {
        let here = current.map(Self.normalize)
        switch self {
        case let .path(path): return Self.normalize(path) == here ? nil : path
        case .pattern: return nil
        case let .section(prefix):
            if let here, Self.isUnder(here, prefix) { return nil }
            return Self.hasParameters(prefix) ? nil : prefix
        case .anywhere, .none: return nil
        }
    }

    /// Whether the preview shows this file now, or can show it.
    public var isFrontend: Bool { self != .none }

    /// Whether `path` is a page of `pattern` (`[x]`, `[...x]`, `:x`, `*` take segments).
    public static func matches(_ path: String, _ pattern: String) -> Bool {
        let have = normalize(path).split(separator: "/").map(String.init)
        let want = normalize(pattern).split(separator: "/").map(String.init)
        var index = 0
        for (offset, part) in want.enumerated() {
            if part.hasPrefix("[[...") || part.hasPrefix("[...") || part == "*" || part.hasPrefix(":") && part.hasSuffix("*") {
                return part.hasPrefix("[[") || have.count > index
            }
            if part.hasSuffix("?") {
                if index < have.count, want.count - offset <= have.count - index { index += 1 }
                continue
            }
            guard index < have.count else { return false }
            if !(part.hasPrefix("[") || part.hasPrefix(":")) && part != have[index] { return false }
            index += 1
        }
        return index == have.count
    }

    static func isUnder(_ path: String, _ prefix: String) -> Bool {
        let want = normalize(prefix).split(separator: "/").map(String.init)
        let have = normalize(path).split(separator: "/").map(String.init)
        guard have.count >= want.count else { return false }
        return matches("/" + have.prefix(want.count).joined(separator: "/"), prefix)
    }

    static func hasParameters(_ path: String) -> Bool { path.contains("[") || path.contains(":") || path.contains("*") }

    /// No query or fragment, one leading slash, no trailing one.
    public static func normalize(_ path: String) -> String {
        var out = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        out = out.split(separator: "#", maxSplits: 1).first.map(String.init) ?? out
        out = "/" + out.split(separator: "/").joined(separator: "/")
        return out
    }
}

/// The route of a changed file, for one app. File routes are read from the file's place
/// (Next app and pages routers, SvelteKit, Astro, Nuxt, React Router and Remix file
/// routes), route config from `app/routes.ts`, and code routes of a Vite app from its
/// `<Route path element>` and `{ path, element }` shapes. A component that is no route
/// is traced through who imports it to the nearest route that uses it.
public final class RouteMap {
    public let stack: LiveStack
    public let root: URL
    public let graph: ImportGraph
    private var configRoutes: [String: LiveRoute]?
    private var codeRoutes: [String: LiveRoute]?

    public init(stack: LiveStack) {
        self.stack = stack
        root = stack.root.resolvingSymlinksInPath()
        graph = ImportGraph(root: stack.root)
    }

    /// The route of a file that changed, and given where the preview is now, the best of
    /// several routes that use it.
    public func route(for file: URL, current: String? = nil) -> LiveRoute {
        let key = ImportGraph.key(file)
        guard key.hasPrefix(root.path + "/") else { return .none }
        let rel = String(key.dropFirst(root.path.count + 1))
        graph.update(file)
        if Self.isConfigOrTool(rel) { return .none }
        if let own = ownRoute(rel) { return own }
        if Self.isGlobal(rel, framework: stack.framework) { return .anywhere }
        // A component: the routes that render it, through its importers.
        let routes = graph.nearest(from: file) { path in
            let other = String(path.dropFirst(self.root.path.count + 1))
            if let route = self.ownRoute(other) { return route.isFrontend }
            return false
        }.compactMap { ownRoute(String($0.dropFirst(root.path.count + 1))) }
        if !routes.isEmpty { return best(routes, current: current) }
        // Imported by the app's shell only (App.tsx, root layout): it shows on every page.
        let shell = graph.nearest(from: file) { path in
            Self.isGlobal(String(path.dropFirst(self.root.path.count + 1)), framework: self.stack.framework)
        }
        if !shell.isEmpty { return .anywhere }
        return Self.isFrontendFile(rel) ? (stack.framework == .vite || stack.framework == .staticHTML ? .anywhere : .none) : .none
    }

    /// Several routes use a file: one the preview is on wins, else the shortest path.
    func best(_ routes: [LiveRoute], current: String?) -> LiveRoute {
        if let current {
            for route in routes {
                switch route {
                case let .path(path) where LiveRoute.normalize(path) == LiveRoute.normalize(current): return route
                case let .pattern(pattern) where LiveRoute.matches(current, pattern): return route
                case let .section(prefix) where LiveRoute.isUnder(current, prefix): return route
                default: continue
                }
            }
        }
        let paths = routes.compactMap { route -> String? in if case let .path(path) = route { path } else { nil } }
        if let shortest = paths.min(by: { ($0.count, $0) < ($1.count, $1) }) { return .path(shortest) }
        return routes[0]
    }

    /// The route a file is by its own place or by route config, nil for a file that is
    /// no route of its own.
    func ownRoute(_ rel: String) -> LiveRoute? {
        switch stack.framework {
        case .next: return Self.next(rel)
        case .svelteKit: return Self.svelteKit(rel)
        case .astro: return Self.astro(rel)
        case .nuxt: return Self.nuxt(rel)
        case .reactRouter, .remix:
            if let config = config()[rel] { return config }
            if rel == "app/root.tsx" || rel == "app/root.jsx" { return .anywhere }
            if hasConfigFile, !usesFlatRoutes { return nil }
            return Self.flatRoute(rel, siblings: siblings(of: rel))
        case .vite:
            if let route = code()[rel] { return route }
            return nil
        case .staticHTML:
            if rel.hasSuffix(".html") {
                let path = "/" + rel
                return .path(path.hasSuffix("/index.html") ? String(path.dropLast("index.html".count)) : path)
            }
            return nil
        }
    }

    // MARK: Next

    static func next(_ rel: String) -> LiveRoute? {
        for base in ["app/", "src/app/"] where rel.hasPrefix(base) {
            let parts = rel.dropFirst(base.count).split(separator: "/").map(String.init)
            guard let file = parts.last else { return nil }
            let name = (file as NSString).deletingPathExtension
            let folders = Array(parts.dropLast())
            if folders.contains(where: { $0.hasPrefix("_") }) { return nil }
            if folders.first == "api" || name == "route" { return LiveRoute.none }
            let segments = folders.filter { !($0.hasPrefix("(") && $0.hasSuffix(")")) && !$0.hasPrefix("@") }
            let path = "/" + segments.joined(separator: "/")
            let ext = (file as NSString).pathExtension
            guard ["tsx", "jsx", "js", "ts", "mdx", "md"].contains(ext) else { return nil }
            switch name {
            case "page": return hasBrackets(path) ? .pattern(path) : .path(path)
            case "layout", "template", "loading", "error", "not-found", "default", "global-error":
                return path == "/" ? .anywhere : .section(path)
            default: return nil
            }
        }
        for base in ["pages/", "src/pages/"] where rel.hasPrefix(base) {
            let inner = String(rel.dropFirst(base.count))
            let ext = (inner as NSString).pathExtension
            guard ["tsx", "jsx", "js", "ts", "mdx", "md"].contains(ext) else { return nil }
            if inner.hasPrefix("api/") { return LiveRoute.none }
            let stem = (inner as NSString).deletingPathExtension
            if ["_app", "_document"].contains(stem) { return .anywhere }
            if stem == "_error" || stem == "404" || stem == "500" { return nil }
            return pagePath(stem)
        }
        return nil
    }

    // MARK: SvelteKit

    static func svelteKit(_ rel: String) -> LiveRoute? {
        guard rel.hasPrefix("src/routes/") else {
            if rel == "src/app.html" || rel.hasPrefix("src/app.") && rel.hasSuffix("css") { return .anywhere }
            return nil
        }
        let parts = rel.dropFirst("src/routes/".count).split(separator: "/").map(String.init)
        guard let file = parts.last else { return nil }
        let folders = parts.dropLast().filter { !($0.hasPrefix("(") && $0.hasSuffix(")")) }
        let path = "/" + folders.joined(separator: "/")
        if file.hasPrefix("+server") { return LiveRoute.none }
        if file.hasPrefix("+page") { return hasBrackets(path) ? .pattern(path) : .path(path) }
        if file.hasPrefix("+layout") || file.hasPrefix("+error") { return path == "/" ? .anywhere : .section(path) }
        return nil
    }

    // MARK: Astro

    static func astro(_ rel: String) -> LiveRoute? {
        guard rel.hasPrefix("src/pages/") else {
            if rel.hasPrefix("src/layouts/") || rel.hasPrefix("src/styles/") { return nil }
            return nil
        }
        let inner = String(rel.dropFirst("src/pages/".count))
        let ext = (inner as NSString).pathExtension
        if ["ts", "js"].contains(ext) { return LiveRoute.none }
        guard ["astro", "md", "mdx", "html", "markdown"].contains(ext) else { return nil }
        if inner.split(separator: "/").contains(where: { $0.hasPrefix("_") }) { return nil }
        return pagePath((inner as NSString).deletingPathExtension)
    }

    // MARK: Nuxt

    static func nuxt(_ rel: String) -> LiveRoute? {
        if rel == "app.vue" || rel == "app/app.vue" || rel.hasPrefix("layouts/") || rel.hasPrefix("app/layouts/") { return .anywhere }
        if rel.hasPrefix("server/") { return LiveRoute.none }
        for base in ["pages/", "app/pages/"] where rel.hasPrefix(base) {
            let inner = String(rel.dropFirst(base.count))
            guard inner.hasSuffix(".vue") else { return nil }
            return pagePath((inner as NSString).deletingPathExtension)
        }
        return nil
    }

    /// `blog/index` is `/blog`, `blog/[id]` a pattern.
    static func pagePath(_ stem: String) -> LiveRoute {
        var segments = stem.split(separator: "/").map(String.init)
        if segments.last == "index" { segments.removeLast() }
        let path = "/" + segments.joined(separator: "/")
        return hasBrackets(path) ? .pattern(path) : .path(path)
    }

    static func hasBrackets(_ path: String) -> Bool { path.contains("[") }

    // MARK: React Router and Remix

    private var hasConfigFile: Bool {
        ["app/routes.ts", "app/routes.js", "app/routes.tsx"].contains { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    private var usesFlatRoutes: Bool {
        guard let text = configText else { return true }
        return text.contains("flatRoutes")
    }

    private var configText: String? {
        for name in ["app/routes.ts", "app/routes.js", "app/routes.tsx"] {
            if let text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) { return text }
        }
        return nil
    }

    private func config() -> [String: LiveRoute] {
        if let configRoutes { return configRoutes }
        let found = configText.map { Self.routeConfig($0, appFolder: "app") } ?? [:]
        configRoutes = found
        return found
    }

    /// The other files of `app/routes`, to tell a layout (`blog.tsx` beside `blog.$slug.tsx`).
    private func siblings(of rel: String) -> [String] {
        guard rel.hasPrefix("app/routes/") else { return [] }
        let folder = root.appendingPathComponent("app/routes")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { Self.flatName($0) }
    }

    static func flatName(_ entry: String) -> String {
        let ext = (entry as NSString).pathExtension
        return ["tsx", "ts", "jsx", "js", "mdx", "md"].contains(ext) ? (entry as NSString).deletingPathExtension : entry
    }

    /// A route of `app/routes` by the flat routes convention of React Router and Remix.
    static func flatRoute(_ rel: String, siblings: [String]) -> LiveRoute? {
        guard rel.hasPrefix("app/routes/") else { return nil }
        let parts = rel.dropFirst("app/routes/".count).split(separator: "/").map(String.init)
        let name: String
        if parts.count == 1 {
            let ext = (parts[0] as NSString).pathExtension
            guard ["tsx", "ts", "jsx", "js", "mdx", "md"].contains(ext) else { return nil }
            name = (parts[0] as NSString).deletingPathExtension
        } else if parts.count == 2, ["route", "index", "_index"].contains((parts[1] as NSString).deletingPathExtension) {
            name = parts[0]
        } else {
            return nil
        }
        // A resource route of the server (`api.users.ts`) shows nothing.
        let ext = (rel as NSString).pathExtension
        if ["ts", "js"].contains(ext), name.hasPrefix("api.") || name.hasPrefix("api/") || name.hasSuffix("[.json]") { return LiveRoute.none }
        let (path, isIndex) = flatPath(name)
        let isLayout = !isIndex && siblings.contains { $0 != name && $0.hasPrefix(name + ".") }
        if isLayout { return path == "/" ? .anywhere : .section(path) }
        if name.hasPrefix("_") && !isIndex && !name.contains(".") { return .anywhere }
        return hasParameters(path) ? .pattern(path) : .path(path)
    }

    static func hasParameters(_ path: String) -> Bool { path.contains(":") || path.contains("*") }

    /// The path of a flat route name: `.` splits, `$x` is a parameter, `_x` a layout
    /// without path, `x_` leaves its layout, `[x]` is literal, `(x)` optional.
    static func flatPath(_ name: String) -> (String, Bool) {
        var segments: [String] = [], current = "", depth = 0
        for character in name {
            if character == "[" { depth += 1 } else if character == "]" { depth -= 1 }
            if character == ".", depth == 0 {
                segments.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        segments.append(current)
        var path: [String] = [], isIndex = false
        for segment in segments {
            if segment == "_index" || segment == "index" && segments.count > 1 && segment == segments.last {
                isIndex = true
                continue
            }
            if segment.hasPrefix("_") { continue }
            var part = segment.hasSuffix("_") ? String(segment.dropLast()) : segment
            if part.hasPrefix("(") && part.hasSuffix(")") { continue }
            if part == "$" {
                part = "*"
            } else if part.hasPrefix("$") {
                part = ":" + part.dropFirst()
            }
            part = part.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
            path.append(part)
        }
        return ("/" + path.joined(separator: "/"), isIndex)
    }

    /// The routes of React Router's `app/routes.ts`: `index`, `route`, `layout` and
    /// `prefix` calls with string arguments and arrays of children. File names are
    /// relative to the app folder.
    public static func routeConfig(_ text: String, appFolder: String) -> [String: LiveRoute] {
        var parser = ConfigParser(text: text)
        let values = parser.values(until: nil)
        var out: [String: LiveRoute] = [:]
        func walk(_ values: [ConfigParser.Value], prefix: String) {
            for value in values {
                switch value {
                case let .array(items): walk(items, prefix: prefix)
                case let .call(name, args):
                    let strings: [String] = args.compactMap { if case let .string(s) = $0 { s.hasPrefix("./") ? String(s.dropFirst(2)) : s } else { nil } }
                    let children: [ConfigParser.Value] = args.compactMap { arg -> [ConfigParser.Value]? in if case let .array(items) = arg { items } else { nil } }.first ?? []
                    switch name {
                    case "index":
                        let path = prefix.isEmpty ? "/" : prefix
                        if let file = strings.first { out[appFolder + "/" + file] = hasParameters(path) ? .pattern(path) : .path(path) }
                    case "route":
                        guard strings.count >= 2 else { continue }
                        let path = join(prefix, strings[0])
                        let route: LiveRoute = !children.isEmpty ? (path == "/" ? .anywhere : .section(path)) : (hasParameters(path) ? .pattern(path) : .path(path))
                        out[appFolder + "/" + strings[1]] = route
                        walk(children, prefix: path == "/" ? "" : path)
                    case "layout":
                        if let file = strings.first { out[appFolder + "/" + file] = prefix.isEmpty ? .anywhere : .section(prefix) }
                        walk(children, prefix: prefix)
                    case "prefix":
                        let path = join(prefix, strings.first ?? "")
                        walk(children, prefix: path == "/" ? "" : path)
                    default:
                        walk(args, prefix: prefix)
                    }
                default: continue
                }
            }
        }
        walk(values, prefix: "")
        return out
    }

    static func join(_ prefix: String, _ path: String) -> String {
        if path.hasPrefix("/") { return LiveRoute.normalize(path) }
        return LiveRoute.normalize(prefix + "/" + path)
    }

    // MARK: Code routes of a Vite app

    private func code() -> [String: LiveRoute] {
        if let codeRoutes { return codeRoutes }
        var found: [String: LiveRoute] = [:]
        let fm = FileManager.default
        let source = fm.fileExists(atPath: root.appendingPathComponent("src").path) ? root.appendingPathComponent("src") : root
        let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var count = 0
        while let url = enumerator?.nextObject() as? URL {
            if StackDetector.skipped.contains(url.lastPathComponent) {
                enumerator?.skipDescendants()
                continue
            }
            guard ["tsx", "jsx", "ts", "js"].contains(url.pathExtension), count < 3000 else { continue }
            count += 1
            guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("path") || text.contains("createFileRoute") else { continue }
            for (file, route) in codeRoutes(text, in: url) {
                let key = ImportGraph.key(file)
                guard key.hasPrefix(root.path + "/") else { continue }
                found[String(key.dropFirst(root.path.count + 1))] = route
            }
        }
        codeRoutes = found
        return found
    }

    /// The routes one file of code declares: the file each names, and its path.
    func codeRoutes(_ text: String, in file: URL) -> [(URL, LiveRoute)] {
        var out: [(URL, LiveRoute)] = []
        func route(_ path: String) -> LiveRoute {
            let clean = LiveRoute.normalize(path)
            return Self.hasParameters(clean) || clean.contains("$") ? .pattern(clean.replacingOccurrences(of: "$", with: ":")) : .path(clean)
        }
        // TanStack Router: the file says its own path.
        if let range = text.range(of: #"createFileRoute\(\s*["']([^"']+)["']"#, options: .regularExpression) {
            let path = text[range].split(whereSeparator: { $0 == "\"" || $0 == "'" }).dropFirst().first.map(String.init) ?? "/"
            out.append((file, route(path)))
        }
        // The names this file imports, and from which file.
        var named: [String: URL] = [:]
        if let regex = try? NSRegularExpression(pattern: #"import\s+(?:(\w+)|\{([^}]*)\})(?:\s*,\s*\{([^}]*)\})?\s+from\s+["']([^"']+)["']"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let specRange = Range(match.range(at: 4), in: text), let resolved = graph.resolve(String(text[specRange]), from: file) else { continue }
                var names: [String] = []
                if let a = Range(match.range(at: 1), in: text) { names.append(String(text[a])) }
                for group in [2, 3] {
                    if let b = Range(match.range(at: group), in: text) {
                        names += text[b].split(separator: ",").map { part in
                            let words = part.split(separator: " ").map(String.init)
                            return words.last ?? ""
                        }
                    }
                }
                for name in names where !name.isEmpty { named[name] = URL(fileURLWithPath: resolved) }
            }
        }
        // Lazy routes: React.lazy(() => import("./pages/About")) bound to a name.
        if let regex = try? NSRegularExpression(pattern: #"(?:const|let)\s+(\w+)\s*=\s*(?:React\.)?lazy\(\s*\(\)\s*=>\s*import\(\s*["']([^"']+)["']"#) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text),
                    let resolved = graph.resolve(String(text[b]), from: file)
                else { continue }
                named[String(text[a])] = URL(fileURLWithPath: resolved)
            }
        }
        let shapes = [
            // <Route path="/about" element={<About />} />, either order.
            #"<Route\b[^>]*?\bpath\s*=\s*["'{]+([^"'}]+)["'}]+[^>]*?\b(?:element\s*=\s*\{\s*<\s*|Component\s*=\s*\{\s*)(\w+)"#,
            #"<Route\b[^>]*?\b(?:element\s*=\s*\{\s*<\s*|Component\s*=\s*\{\s*)(\w+)(?:(?!<Route)[^\n]){0,160}?\bpath\s*=\s*["'{]+([^"'}]+)["'}]+"#,
            // { path: "/about", element: <About /> } or Component: About, either order.
            #"path\s*:\s*["']([^"']+)["'][^{}]*?(?:element\s*:\s*<\s*|Component\s*:\s*|component\s*:\s*)(\w+)"#,
            #"(?:element\s*:\s*<\s*|Component\s*:\s*|component\s*:\s*)(\w+)[^{}]*?path\s*:\s*["']([^"']+)["']"#,
        ]
        for (index, shape) in shapes.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: shape, options: [.dotMatchesLineSeparators]) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { continue }
                let (path, name) = index % 2 == 0 ? (String(text[a]), String(text[b])) : (String(text[b]), String(text[a]))
                guard let target = named[name] else { continue }
                // An object route with children is a layout of what is under it.
                let after = text[Range(match.range, in: text)!.upperBound...].prefix(400)
                if index >= 2, after.range(of: #"^[^{}]*children\s*:"#, options: .regularExpression) != nil {
                    let clean = LiveRoute.normalize(path)
                    out.append((target, clean == "/" ? .anywhere : .section(clean)))
                } else {
                    out.append((target, route(path)))
                }
            }
        }
        // { path: "/about", lazy: () => import("./routes/about") }
        if let regex = try? NSRegularExpression(pattern: #"path\s*:\s*["']([^"']+)["'][^{}]*?lazy\s*:\s*\(\)\s*=>\s*import\(\s*["']([^"']+)["']"#, options: [.dotMatchesLineSeparators]) {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text),
                    let resolved = graph.resolve(String(text[b]), from: file)
                else { continue }
                out.append((URL(fileURLWithPath: resolved), route(String(text[a]))))
            }
        }
        return out
    }

    /// Forgets route config and code routes, after a file that declares them changed.
    public func forget() {
        configRoutes = nil
        codeRoutes = nil
    }

    // MARK: Kinds of files

    static func isConfigOrTool(_ rel: String) -> Bool {
        let name = (rel as NSString).lastPathComponent
        if ["package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "bun.lock", "tsconfig.json", ".gitignore", "README.md"]
            .contains(name)
        {
            return true
        }
        if name.range(of: #"^(vite|next|astro|svelte|nuxt|tailwind|postcss|eslint|prettier|vitest|playwright|jest|react-router|remix)\.config\."#, options: .regularExpression)
            != nil
        {
            return true
        }
        if rel.range(of: #"(^|/)(__tests__|tests?|e2e)/"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.(test|spec)\.[jt]sx?$"#, options: .regularExpression) != nil { return true }
        if name.range(of: #"\.server\.[jt]sx?$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// A file that is on every page: the app's shell, global styles, the html page.
    static func isGlobal(_ rel: String, framework: LiveStack.Framework) -> Bool {
        let name = (rel as NSString).lastPathComponent
        if ["index.html", "App.tsx", "App.jsx", "App.vue", "App.svelte", "main.tsx", "main.jsx", "main.ts", "main.js", "root.tsx", "root.jsx", "app.vue"]
            .contains(name), !rel.contains("/routes/"), !rel.contains("/pages/")
        {
            return framework != .next || name == "index.html"
        }
        if ["globals.css", "global.css", "index.css", "app.css", "main.css", "styles.css", "tailwind.css"].contains(name) { return true }
        if rel.hasPrefix("public/") || rel.hasPrefix("static/") { return true }
        return false
    }

    static func isFrontendFile(_ rel: String) -> Bool {
        let ext = (rel as NSString).pathExtension.lowercased()
        return ["tsx", "jsx", "vue", "svelte", "astro", "css", "scss", "sass", "less", "html", "mdx", "svg", "png", "jpg", "jpeg", "webp", "gif"]
            .contains(ext) || (["ts", "js"].contains(ext) && (rel.hasPrefix("src/") || rel.hasPrefix("app/")))
    }
}

/// Reads the shape of a route config: calls, strings and arrays, everything else skipped.
struct ConfigParser {
    indirect enum Value: Equatable {
        case string(String)
        case array([Value])
        case call(String, [Value])
        case other
    }

    private let characters: [Character]
    private var index = 0

    init(text: String) {
        // Comments are taken out first, so a commented route is no route.
        var clean = text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
        clean = clean.replacingOccurrences(of: #"(?m)^\s*//.*$"#, with: "", options: .regularExpression)
        characters = Array(clean)
    }

    mutating func values(until end: Character?) -> [Value] {
        var out: [Value] = []
        while index < characters.count {
            let c = characters[index]
            if let end, c == end {
                index += 1
                return out
            }
            if c == "\"" || c == "'" || c == "`" {
                out.append(.string(string(c)))
            } else if c == "[" {
                index += 1
                out.append(.array(values(until: "]")))
            } else if c == "(" || c == "{" {
                index += 1
                out.append(contentsOf: values(until: c == "(" ? ")" : "}"))
            } else if c.isLetter || c == "_" || c == "$" {
                let word = identifier()
                skipSpace()
                if index < characters.count, characters[index] == "(" {
                    index += 1
                    out.append(.call(word, values(until: ")")))
                }
            } else {
                index += 1
            }
        }
        return out
    }

    private mutating func string(_ quote: Character) -> String {
        index += 1
        var out = ""
        while index < characters.count, characters[index] != quote {
            if characters[index] == "\\", index + 1 < characters.count { index += 1 }
            out.append(characters[index])
            index += 1
        }
        index += 1
        return out
    }

    private mutating func identifier() -> String {
        var out = ""
        while index < characters.count, characters[index].isLetter || characters[index].isNumber || characters[index] == "_" || characters[index] == "$" || characters[index] == "." {
            out.append(characters[index])
            index += 1
        }
        return out.split(separator: ".").last.map(String.init) ?? out
    }

    private mutating func skipSpace() {
        while index < characters.count, characters[index].isWhitespace { index += 1 }
    }
}
