import Foundation

/// An extension from Open VSX that is installed, with the icon themes it brings.
public struct InstalledIcons: Codable, Sendable, Equatable, Identifiable {
    public struct Theme: Codable, Sendable, Equatable {
        public var id: String
        public var label: String
        public var path: String
    }

    public var namespace: String
    public var name: String
    public var version: String
    public var title: String
    public var themes: [Theme]
    /// Its folder in the library.
    public var folder: String
    public var id: String { "\(namespace).\(name)" }
}

/// The icon themes installed from Open VSX, each in a folder of its own under the app's
/// support folder. Only JSON, SVG, PNG and license files are taken out of a .vsix.
public struct IconThemeLibrary: Sendable {
    public let folder: URL
    static let record = "installed.json"

    public init(folder: URL) { self.folder = folder }

    /// What may be taken out of a .vsix: the extension's files of these kinds, nothing else.
    public static func keeps(_ name: String) -> Bool {
        guard name.hasPrefix("extension/") else { return false }
        let last = (name as NSString).lastPathComponent.lowercased()
        if last.hasPrefix("license") || last.hasPrefix("licence") { return true }
        return ["json", "svg", "png"].contains((last as NSString).pathExtension)
    }

    public func installed() -> [InstalledIcons] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { name in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name).appendingPathComponent(Self.record)) else { return nil }
            return try? JSONDecoder().decode(InstalledIcons.self, from: data)
        }
    }

    /// Unpacks a .vsix, checks that it brings an icon theme that can be read, and puts it in
    /// place of an older version of the same extension.
    @discardableResult
    public func install(vsix: Data, hit: OpenVSX.Hit, limits: SafeZip.Limits = SafeZip.Limits()) throws -> InstalledIcons {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let incoming = folder.appendingPathComponent(".incoming-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: incoming) }
        try SafeZip.extract(vsix, to: incoming, limits: limits, keep: Self.keeps)
        let root = incoming.appendingPathComponent("extension")
        guard let manifest = try? Data(contentsOf: root.appendingPathComponent("package.json")) else { throw OpenVSX.Failure.noIconTheme }
        let contributions = OpenVSX.iconThemes(manifest)
        var themes: [InstalledIcons.Theme] = []
        for contribution in contributions {
            let file = root.appendingPathComponent(contribution.path).standardizedFileURL
            guard file.path.hasPrefix(root.standardizedFileURL.path + "/"), (try? IconTheme.load(file: file, root: root)) != nil else { continue }
            themes.append(InstalledIcons.Theme(id: contribution.id, label: contribution.label, path: contribution.path))
        }
        guard !themes.isEmpty else { throw OpenVSX.Failure.noIconTheme }
        let info = (try? JSONSerialization.jsonObject(with: JSONC.plain(manifest))) as? [String: Any]
        let version = hit.version ?? info?["version"] as? String ?? "0"
        let name = Self.folderName(hit.namespace, hit.name, version)
        let record = InstalledIcons(namespace: hit.namespace, name: hit.name, version: version,
                                    title: hit.displayName ?? info?["displayName"] as? String ?? hit.name, themes: themes, folder: name)
        try JSONEncoder().encode(record).write(to: incoming.appendingPathComponent(Self.record))
        for old in installed() where old.id == record.id { try? fm.removeItem(at: folder.appendingPathComponent(old.folder)) }
        let target = folder.appendingPathComponent(name)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: incoming, to: target)
        return record
    }

    public func remove(_ id: String) throws {
        for found in installed() where found.id == id {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(found.folder))
        }
    }

    /// Reads one of an installed extension's themes.
    public func load(_ icons: InstalledIcons, theme: String) throws -> IconTheme {
        guard let found = icons.themes.first(where: { $0.id == theme }) ?? icons.themes.first else { throw OpenVSX.Failure.noIconTheme }
        let root = folder.appendingPathComponent(icons.folder).appendingPathComponent("extension")
        return try IconTheme.load(file: root.appendingPathComponent(found.path), root: root)
    }

    /// A folder name made only of safe characters.
    static func folderName(_ namespace: String, _ name: String, _ version: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let clean = "\(namespace).\(name)-\(version)".map { allowed.contains($0) ? $0 : "_" }
        let text = String(clean).replacingOccurrences(of: "..", with: "_")
        return text.hasPrefix(".") ? "_" + text.dropFirst() : text
    }
}
