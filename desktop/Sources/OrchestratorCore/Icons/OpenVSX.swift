import CryptoKit
import Foundation

/// What fetches a page. The app's goes to the network, the tests' gives recorded answers.
public protocol OpenVSXTransport: Sendable {
    /// The body of an answer of at most `most` bytes, else an error.
    func get(_ url: URL, most: Int) async throws -> Data
}

/// The Open VSX registry, and only it. The marketplace of Microsoft is never asked: its
/// terms keep it for their own products.
public struct OpenVSX: Sendable {
    public static let api = URL(string: "https://open-vsx.org/api")!
    /// Open VSX itself, and the host it sends downloads to.
    public static let hosts: Set<String> = ["open-vsx.org", "openvsx.eclipsecontent.org"]
    /// The most a .vsix may weigh.
    public static let mostDownload = 64 << 20
    static let mostPage = 4 << 20

    public enum Failure: Error, Equatable {
        case notOpenVSX(String)
        case unreadable(String)
        case checksum
        case noIconTheme
    }

    /// One extension as a search finds it.
    public struct Hit: Sendable, Equatable, Identifiable, Decodable {
        public var namespace: String
        public var name: String
        public var version: String?
        public var displayName: String?
        public var description: String?
        public var downloadCount: Int?
        public var files: Files?
        public var id: String { "\(namespace).\(name)" }
        public var title: String { displayName ?? name }

        public struct Files: Sendable, Equatable, Decodable {
            public var download: URL?
            public var icon: URL?
            public var sha256: URL?
            public var manifest: URL?
        }

        public init(namespace: String, name: String, version: String? = nil, displayName: String? = nil, description: String? = nil,
                    downloadCount: Int? = nil, files: Files? = nil) {
            self.namespace = namespace
            self.name = name
            self.version = version
            self.displayName = displayName
            self.description = description
            self.downloadCount = downloadCount
            self.files = files
        }
    }

    /// One icon theme an extension brings, as its package.json says.
    public struct Contribution: Sendable, Equatable {
        public var id: String
        public var label: String
        public var path: String
    }

    public let transport: OpenVSXTransport

    public init(transport: OpenVSXTransport) { self.transport = transport }

    public static func searchURL(_ query: String, size: Int = 30) -> URL {
        var parts = URLComponents(url: api.appendingPathComponent("-/search"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "category", value: "Themes"), URLQueryItem(name: "query", value: query),
                            URLQueryItem(name: "size", value: String(size))]
        return parts.url!
    }

    public static func metadataURL(_ namespace: String, _ name: String) -> URL {
        api.appendingPathComponent(namespace).appendingPathComponent(name)
    }

    /// The package.json of one version, which says what the extension contributes.
    public static func manifestURL(_ hit: Hit) -> URL? {
        if let manifest = hit.files?.manifest { return manifest }
        guard let version = hit.version else { return nil }
        return metadataURL(hit.namespace, hit.name).appendingPathComponent(version).appendingPathComponent("file/package.json")
    }

    /// Only https to Open VSX's own hosts.
    public static func allowed(_ url: URL) -> Bool {
        url.scheme == "https" && hosts.contains(url.host?.lowercased() ?? "")
    }

    func fetch(_ url: URL, most: Int = OpenVSX.mostPage) async throws -> Data {
        guard Self.allowed(url) else { throw Failure.notOpenVSX(url.absoluteString) }
        return try await transport.get(url, most: most)
    }

    /// Extensions in the Themes category that match the words.
    public func search(_ query: String) async throws -> [Hit] {
        struct Answer: Decodable { var extensions: [Hit] }
        let data = try await fetch(Self.searchURL(query))
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw Failure.unreadable("the search") }
        return answer.extensions
    }

    /// The icon themes a package.json contributes.
    public static func iconThemes(_ manifest: Data) -> [Contribution] {
        guard let object = try? JSONSerialization.jsonObject(with: JSONC.plain(manifest)) as? [String: Any],
              let contributes = object["contributes"] as? [String: Any],
              let themes = contributes["iconThemes"] as? [[String: Any]] else { return [] }
        return themes.compactMap { theme in
            guard let id = theme["id"] as? String, let path = theme["path"] as? String else { return nil }
            return Contribution(id: id, label: theme["label"] as? String ?? id, path: path)
        }
    }

    /// The words of a query, as a search compares them: lower case letters and digits.
    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Whether every word he typed is in the hit's names or description. Open VSX also
    /// gives fuzzy hits for words that are in none of them (a typo found five themes),
    /// and those are left out, so a typo says that no theme has these words (UX-38).
    public static func matches(_ hit: Hit, _ query: String) -> Bool {
        let said = words(query)
        guard !said.isEmpty else { return false }
        let text = [hit.namespace, hit.name, hit.displayName ?? "", hit.description ?? ""].joined(separator: " ").lowercased()
        let squeezed = words(text).joined()
        return said.allSatisfy { text.contains($0) || squeezed.contains($0) }
    }

    /// Whether the extension is above all an icon theme, and not a tool (a formatter, a
    /// language) that ships one beside its code: no code of its own to run, or icons in
    /// its title or name. Not its description: a formatter "with custom icons" is a formatter.
    public static func isMainlyIcons(_ hit: Hit, manifest: Data) -> Bool {
        let object = (try? JSONSerialization.jsonObject(with: JSONC.plain(manifest))) as? [String: Any] ?? [:]
        if [hit.name, hit.displayName ?? ""].joined(separator: " ").lowercased().contains("icon") { return true }
        let categories = Set((object["categories"] as? [String] ?? []).map { $0.lowercased() })
        guard categories.isDisjoint(with: toolCategories) else { return false }
        return object["main"] == nil && object["browser"] == nil
    }

    /// What a tool is filed under, as VS Code names its categories.
    static let toolCategories: Set<String> = ["formatters", "linters", "programming languages", "debuggers", "snippets",
                                              "testing", "notebooks", "scm providers", "language packs", "keymaps", "azure",
                                              "data science", "machine learning", "extension packs"]

    /// Search, keeping only extensions that are about the words and bring a file icon
    /// theme as what they are for. Each found one's package.json is read to know. One
    /// that can not be read is left out.
    public func searchIconThemes(_ query: String, most: Int = 24) async throws -> [Hit] {
        let hits = try await search(query).filter { Self.matches($0, query) }.prefix(most)
        let kept = await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, hit) in hits.enumerated() {
                group.addTask {
                    guard let url = Self.manifestURL(hit), let manifest = try? await fetch(url) else { return (index, false) }
                    return (index, !Self.iconThemes(manifest).isEmpty && Self.isMainlyIcons(hit, manifest: manifest))
                }
            }
            var kept = Set<Int>()
            for await (index, has) in group where has { kept.insert(index) }
            return kept
        }
        return hits.enumerated().filter { kept.contains($0.offset) }.map(\.element)
    }

    /// The most an extension's own picture may weigh.
    public static let mostPicture = 512 << 10

    /// The extension's own picture (its logo), for its row in the results. Nil where it
    /// names none or it is not on Open VSX.
    public func picture(_ hit: Hit) async -> Data? {
        guard let url = hit.files?.icon, Self.allowed(url) else { return nil }
        return try? await fetch(url, most: Self.mostPicture)
    }

    /// The .vsix of a found extension, checked against the checksum Open VSX publishes.
    public func download(_ hit: Hit) async throws -> Data {
        guard let url = hit.files?.download else { throw Failure.unreadable("the download of \(hit.id)") }
        let data = try await fetch(url, most: Self.mostDownload)
        if let sum = hit.files?.sha256 {
            let text = String(decoding: try await fetch(sum), as: UTF8.self)
            let expected = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init)?.lowercased() ?? ""
            guard expected == Self.sha256(data) else { throw Failure.checksum }
        }
        return data
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The network, through URLSession, with a cap on size and on time, and no redirect
/// outside Open VSX's hosts.
public final class OpenVSXNetwork: NSObject, OpenVSXTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpAdditionalHeaders = ["User-Agent": "Orchestrator", "Accept": "application/json"]
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public override init() {}

    public func get(_ url: URL, most: Int) async throws -> Data {
        guard OpenVSX.allowed(url) else { throw OpenVSX.Failure.notOpenVSX(url.absoluteString) }
        let (data, answer) = try await session.data(from: url)
        guard let http = answer as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OpenVSX.Failure.unreadable(url.lastPathComponent)
        }
        guard data.count <= most else { throw SafeZip.Failure.tooBig }
        return data
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(OpenVSX.allowed) == true ? request : nil)
    }
}
