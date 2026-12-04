import Foundation

/// A VS Code file icon theme: which picture each file and folder gets. Read from the
/// theme's JSON, as `contributes.iconThemes` in an extension's package.json names it.
/// Pictures are SVG or PNG files inside the extension. Themes made of a font's characters
/// are not drawn: their icons count as missing, so the theme's defaults or ours stand in.
public struct IconTheme: Sendable, Equatable {
    public enum Variant: Sendable, Equatable { case dark, light, highContrast }

    /// One set of associations. The theme has one, and may have a `light` and a
    /// `highContrast` one whose entries win over it.
    public struct Associations: Sendable, Equatable {
        public var file: String?
        public var folder: String?
        public var folderExpanded: String?
        public var rootFolder: String?
        public var rootFolderExpanded: String?
        public var fileExtensions: [String: String] = [:]
        public var fileNames: [String: String] = [:]
        public var folderNames: [String: String] = [:]
        public var folderNamesExpanded: [String: String] = [:]
        public var rootFolderNames: [String: String] = [:]
        public var rootFolderNamesExpanded: [String: String] = [:]
        public var languageIds: [String: String] = [:]

        init(_ json: [String: Any]) {
            func text(_ key: String) -> String? { json[key] as? String }
            // Names are matched in lower case, as VS Code matches them.
            func table(_ key: String) -> [String: String] {
                guard let found = json[key] as? [String: Any] else { return [:] }
                var table: [String: String] = [:]
                table.reserveCapacity(found.count)
                for (name, value) in found { if let value = value as? String { table[name.lowercased()] = value } }
                return table
            }
            file = text("file")
            folder = text("folder")
            folderExpanded = text("folderExpanded")
            rootFolder = text("rootFolder")
            rootFolderExpanded = text("rootFolderExpanded")
            fileExtensions = table("fileExtensions")
            fileNames = table("fileNames")
            folderNames = table("folderNames")
            folderNamesExpanded = table("folderNamesExpanded")
            rootFolderNames = table("rootFolderNames")
            rootFolderNamesExpanded = table("rootFolderNamesExpanded")
            languageIds = table("languageIds")
        }
    }

    public enum Failure: Error, Equatable {
        case unreadable(String)
        case tooBig
        case notATheme
    }

    /// The most a theme's JSON may weigh.
    public static let most = 16 << 20

    /// The pictures by the theme's names for them, each a file inside the extension.
    public let icons: [String: URL]
    public let base: Associations
    public let light: Associations?
    public let highContrast: Associations?
    /// Icons the theme draws with a font, which are left out.
    public let fontIcons: Int

    /// Reads a theme. `file` is its JSON, `root` the folder no picture may lie outside of.
    public static func load(file: URL, root: URL) throws -> IconTheme {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size <= most else { throw Failure.tooBig }
        guard let data = try? Data(contentsOf: file) else { throw Failure.unreadable(file.lastPathComponent) }
        return try parse(data, folder: file.deletingLastPathComponent(), root: root)
    }

    /// Parses a theme's JSON. Paths of pictures are taken from `folder`.
    public static func parse(_ data: Data, folder: URL, root: URL) throws -> IconTheme {
        guard data.count <= most else { throw Failure.tooBig }
        guard let object = try? JSONSerialization.jsonObject(with: JSONC.plain(data)), let json = object as? [String: Any] else {
            throw Failure.unreadable("the theme's JSON")
        }
        guard let definitions = json["iconDefinitions"] as? [String: Any] else { throw Failure.notATheme }
        let rootPath = root.standardizedFileURL.path
        var icons: [String: URL] = [:]
        icons.reserveCapacity(definitions.count)
        var fonts = 0
        for (name, value) in definitions {
            guard let definition = value as? [String: Any] else { continue }
            guard let path = definition["iconPath"] as? String else {
                if definition["fontCharacter"] != nil { fonts += 1 }
                continue
            }
            if let url = picture(path, folder: folder, rootPath: rootPath) { icons[name] = url }
        }
        return IconTheme(icons: icons, base: Associations(json),
                         light: (json["light"] as? [String: Any]).map(Associations.init),
                         highContrast: (json["highContrast"] as? [String: Any]).map(Associations.init),
                         fontIcons: fonts)
    }

    /// The file a theme's path names, only an SVG or PNG and never outside the extension.
    static func picture(_ path: String, folder: URL, rootPath: String) -> URL? {
        guard !path.isEmpty, !path.contains("\0"), !path.hasPrefix("/"), !path.contains("://") else { return nil }
        let url = folder.appendingPathComponent(path).standardizedFileURL
        guard url.path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
        guard ["svg", "png"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private func sets(_ variant: Variant) -> [Associations] {
        switch variant {
        case .dark: [base]
        case .light: [light, base].compactMap { $0 }
        case .highContrast: [highContrast, base].compactMap { $0 }
        }
    }

    /// The picture of a file: by its name (also with its folder before it), then by its
    /// extensions from the longest (`d.ts` before `ts`), then by its language, then the
    /// theme's file. Nil where the theme has none.
    public func file(_ name: String, parent: String? = nil, variant: Variant = .dark) -> URL? {
        let lower = name.lowercased()
        let sets = sets(variant)
        func first(_ key: String, _ table: KeyPath<Associations, [String: String]>) -> URL? {
            for set in sets { if let id = set[keyPath: table][key], let url = icons[id] { return url } }
            return nil
        }
        if let parent, let found = first(parent.lowercased() + "/" + lower, \.fileNames) { return found }
        if let found = first(lower, \.fileNames) { return found }
        for ext in Self.extensions(lower) { if let found = first(ext, \.fileExtensions) { return found } }
        if let language = LanguageIds.of(name), let found = first(language, \.languageIds) { return found }
        for set in sets { if let id = set.file, let url = icons[id] { return url } }
        return nil
    }

    /// The picture of a folder, open or closed: by its name, then the theme's folder.
    public func folder(_ name: String, open: Bool, root: Bool = false, variant: Variant = .dark) -> URL? {
        let lower = name.lowercased()
        let sets = sets(variant)
        let named: [KeyPath<Associations, [String: String]>] = root
            ? (open ? [\.rootFolderNamesExpanded, \.folderNamesExpanded] : [\.rootFolderNames, \.folderNames])
            : (open ? [\.folderNamesExpanded] : [\.folderNames])
        for table in named {
            for set in sets { if let id = set[keyPath: table][lower], let url = icons[id] { return url } }
        }
        var plain: [KeyPath<Associations, String?>] = open ? [\.folderExpanded, \.folder] : [\.folder]
        if root { plain.insert(contentsOf: open ? [\.rootFolderExpanded, \.rootFolder] : [\.rootFolder], at: 0) }
        for key in plain {
            for set in sets { if let id = set[keyPath: key], let url = icons[id] { return url } }
        }
        return nil
    }

    /// The extensions of a name, longest first: "a.d.ts" gives "d.ts" and "ts", ".eslintrc.json"
    /// gives "eslintrc.json" and "json".
    public static func extensions(_ lower: String) -> [String] {
        var found: [String] = []
        var index = lower.startIndex
        while let dot = lower[index...].firstIndex(of: ".") {
            let rest = lower[lower.index(after: dot)...]
            if !rest.isEmpty { found.append(String(rest)) }
            index = lower.index(after: dot)
        }
        return found
    }
}

/// JSON with comments and trailing commas, as VS Code reads it, made plain.
public enum JSONC {
    public static func plain(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0, inString = false
        while i < bytes.count {
            let c = bytes[i]
            if inString {
                out.append(c)
                if c == UInt8(ascii: "\\"), i + 1 < bytes.count {
                    out.append(bytes[i + 1])
                    i += 2
                    continue
                }
                if c == UInt8(ascii: "\"") { inString = false }
                i += 1
                continue
            }
            if c == UInt8(ascii: "\"") {
                inString = true
                out.append(c)
                i += 1
            } else if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                while i < bytes.count, bytes[i] != UInt8(ascii: "\n") { i += 1 }
            } else if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "*") {
                i += 2
                while i + 1 < bytes.count, !(bytes[i] == UInt8(ascii: "*") && bytes[i + 1] == UInt8(ascii: "/")) { i += 1 }
                i += 2
            } else if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                // A comma before the end of an object or a list goes.
                var back = out.count - 1
                while back >= 0, [0x20, 0x09, 0x0A, 0x0D].contains(out[back]) { back -= 1 }
                if back >= 0, out[back] == UInt8(ascii: ",") { out.remove(at: back) }
                out.append(c)
                i += 1
            } else {
                out.append(c)
                i += 1
            }
        }
        return Data(out)
    }
}
