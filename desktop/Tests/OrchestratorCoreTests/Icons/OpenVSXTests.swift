import XCTest

@testable import OrchestratorCore

/// Answers recorded from open-vsx.org on 2026-12-04, given back without a network.
final class Recorded: OpenVSXTransport, @unchecked Sendable {
    var pages: [String: Data] = [:]
    private(set) var asked: [URL] = []
    private let lock = NSLock()

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/openvsx")

    static func fixture(_ name: String) -> Data { (try? Data(contentsOf: folder.appendingPathComponent(name))) ?? Data() }

    func get(_ url: URL, most: Int) async throws -> Data {
        lock.lock()
        asked.append(url)
        let page = pages[url.absoluteString]
        lock.unlock()
        guard let page else { throw URLError(.fileDoesNotExist) }
        guard page.count <= most else { throw SafeZip.Failure.tooBig }
        return page
    }

    var askedHosts: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(asked.compactMap(\.host))
    }
}

final class OpenVSXTests: XCTestCase {
    func recorded() -> Recorded {
        let transport = Recorded()
        transport.pages[OpenVSX.searchURL("icons").absoluteString] = Recorded.fixture("search-icons.json")
        let api = "https://open-vsx.org/api"
        transport.pages["\(api)/vscode-icons-team/vscode-icons/13.0.0/file/package.json"] = Recorded.fixture("manifest-vscode-icons.json")
        transport.pages["\(api)/miguelsolorio/fluent-icons/0.0.19/file/package.json"] = Recorded.fixture("manifest-fluent-icons.json")
        transport.pages["\(api)/BeardedBear/beardedicons/1.22.0/file/package.json"] = Recorded.fixture("manifest-beardedicons.json")
        // sharp-icons' package.json was not recorded: it can not be read, and is left out.
        return transport
    }

    func testTheSearchAsksOpenVSXInTheThemesCategory() {
        let url = OpenVSX.searchURL("material icons")
        XCTAssertEqual(url.host, "open-vsx.org")
        XCTAssertEqual(url.path, "/api/-/search")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "category" }?.value, "Themes")
        XCTAssertEqual(items.first { $0.name == "query" }?.value, "material icons")
        XCTAssertEqual(OpenVSX.metadataURL("PKief", "material-icon-theme").absoluteString, "https://open-vsx.org/api/PKief/material-icon-theme")
    }

    func testTheRecordedSearchIsRead() async throws {
        let hits = try await OpenVSX(transport: recorded()).search("icons")
        XCTAssertEqual(hits.map(\.id), ["vscode-icons-team.vscode-icons", "rylydou.sharp-icons", "BeardedBear.beardedicons", "miguelsolorio.fluent-icons"])
        let first = try XCTUnwrap(hits.first)
        XCTAssertEqual(first.title, "vscode-icons")
        XCTAssertEqual(first.version, "13.0.0")
        XCTAssertEqual(first.files?.download?.absoluteString,
                       "https://open-vsx.org/api/vscode-icons-team/vscode-icons/13.0.0/file/vscode-icons-team.vscode-icons-13.0.0.vsix")
        XCTAssertNotNil(first.files?.sha256)
    }

    func testOnlyExtensionsThatBringFileIconThemesAreShown() async throws {
        let transport = recorded()
        let hits = try await OpenVSX(transport: transport).searchIconThemes("icons")
        XCTAssertEqual(hits.map(\.id), ["vscode-icons-team.vscode-icons", "BeardedBear.beardedicons"],
                       "fluent-icons brings product icons only, and sharp-icons could not be read")
        XCTAssertEqual(transport.askedHosts, ["open-vsx.org"])
    }

    /// UX-38: fuzzy hits for a typo, and tools that ship an icon theme beside their code.
    func testOnlyHitsAboutTheWordsAndMainlyIconsAreShown() async throws {
        let hit = OpenVSX.Hit(namespace: "no-pixie", name: "no-pixie-icons", displayName: "No Pixie Icon Theme", description: "A minimal icon theme for VS Code")
        XCTAssertTrue(OpenVSX.matches(hit, "pixie"))
        XCTAssertTrue(OpenVSX.matches(hit, "No Pixie"))
        XCTAssertTrue(OpenVSX.matches(hit, "nopixie"), "words written together still find it")
        XCTAssertTrue(OpenVSX.matches(hit, "minimal icons"))
        XCTAssertFalse(OpenVSX.matches(hit, "zzqqxx-no-such-theme"), "a typo finds nothing")
        XCTAssertFalse(OpenVSX.matches(hit, "   "))

        let formatter = OpenVSX.Hit(namespace: "esbenp", name: "prettier-vscode", displayName: "Prettier - Code formatter", description: "Code formatter using prettier")
        let tool = Data(#"{"main": "./dist/extension.js", "contributes": {"iconThemes": [{"id": "p", "path": "p.json"}]}}"#.utf8)
        let pure = Data(#"{"contributes": {"iconThemes": [{"id": "p", "path": "p.json"}]}}"#.utf8)
        XCTAssertFalse(OpenVSX.isMainlyIcons(formatter, manifest: tool))
        XCTAssertTrue(OpenVSX.isMainlyIcons(formatter, manifest: pure))
        XCTAssertTrue(OpenVSX.isMainlyIcons(hit, manifest: tool), "an icon pack with code of its own is still an icon pack")
        // Found on open-vsx.org for "prettier" (scenario K rerun): its description names icons.
        let zab = OpenVSX.Hit(namespace: "Nawfs254", name: "vscode-zab-formatter", displayName: "ZAB ERP Formatter & Tools",
                              description: "Prettier-like formatter, syntax highlighting, autocompletion snippets, diagnostics validation, and custom icons for ZAB ERP files")
        XCTAssertFalse(OpenVSX.isMainlyIcons(zab, manifest: tool), "a formatter with custom icons is a formatter")
        let filed = Data(#"{"categories": ["Formatters", "Themes"], "contributes": {"iconThemes": [{"id": "z", "path": "z.json"}]}}"#.utf8)
        XCTAssertFalse(OpenVSX.isMainlyIcons(zab, manifest: filed), "filed as a formatter, even without code of its own")
        XCTAssertTrue(OpenVSX.isMainlyIcons(hit, manifest: filed), "icons in its title win")

        let transport = recorded()
        let none = try await OpenVSX(transport: transport).search("icons").filter { OpenVSX.matches($0, "zzqqxx") }
        XCTAssertEqual(none, [])
    }

    func testAnExtensionsPictureComesOnlyFromOpenVSX() async {
        let transport = recorded()
        let logo = "https://open-vsx.org/api/vscode-icons-team/vscode-icons/13.0.0/file/logo.png"
        transport.pages[logo] = Data([0x89, 0x50])
        var hit = OpenVSX.Hit(namespace: "a", name: "b", files: .init(icon: URL(string: logo)))
        let found = await OpenVSX(transport: transport).picture(hit)
        XCTAssertEqual(found, Data([0x89, 0x50]))
        hit.files?.icon = URL(string: "https://example.invalid/logo.png")
        let refused = await OpenVSX(transport: transport).picture(hit)
        XCTAssertNil(refused)
        XCTAssertEqual(transport.askedHosts, ["open-vsx.org"])
    }

    func testIconThemesOfAManifest() {
        XCTAssertEqual(OpenVSX.iconThemes(Recorded.fixture("manifest-vscode-icons.json")),
                       [OpenVSX.Contribution(id: "vscode-icons", label: "VSCode Icons", path: "dist/src/vsicons-icon-theme.json")])
        XCTAssertEqual(OpenVSX.iconThemes(Recorded.fixture("manifest-fluent-icons.json")), [])
        XCTAssertEqual(OpenVSX.iconThemes(Data("nonsense".utf8)), [])
    }

    func testTheMetadataRecordedNamesItsFiles() throws {
        struct Meta: Decodable { var files: OpenVSX.Hit.Files }
        let meta = try JSONDecoder().decode(Meta.self, from: Recorded.fixture("meta-vscode-icons.json"))
        XCTAssertEqual(meta.files.manifest?.absoluteString, "https://open-vsx.org/api/vscode-icons-team/vscode-icons/13.0.0/file/package.json")
    }

    func testNeverAnyHostButOpenVSX() async {
        XCTAssertTrue(OpenVSX.allowed(URL(string: "https://open-vsx.org/api/x")!))
        XCTAssertTrue(OpenVSX.allowed(URL(string: "https://openvsx.eclipsecontent.org/x/y.vsix")!))
        XCTAssertFalse(OpenVSX.allowed(URL(string: "http://open-vsx.org/api/x")!), "never plain http")
        XCTAssertFalse(OpenVSX.allowed(URL(string: "https://marketplace.visualstudio.com/_apis/public/gallery")!))
        XCTAssertFalse(OpenVSX.allowed(URL(string: "https://open-vsx.org.evil.com/x")!))
        let hit = OpenVSX.Hit(namespace: "a", name: "b", version: "1", files: .init(download: URL(string: "https://marketplace.visualstudio.com/x.vsix")))
        let transport = Recorded()
        do {
            _ = try await OpenVSX(transport: transport).download(hit)
            XCTFail("a download from elsewhere is refused")
        } catch {
            XCTAssertEqual(error as? OpenVSX.Failure, .notOpenVSX("https://marketplace.visualstudio.com/x.vsix"))
        }
        XCTAssertTrue(transport.asked.isEmpty, "nothing was asked")
    }

    func testADownloadMustMatchItsChecksum() async throws {
        var zip = ZipMaker()
        zip.add("extension/package.json", "{}")
        let vsix = zip.make()
        let download = URL(string: "https://open-vsx.org/api/a/b/1/file/a.b-1.vsix")!, sum = URL(string: "https://open-vsx.org/api/a/b/1/file/a.b-1.sha256")!
        let hit = OpenVSX.Hit(namespace: "a", name: "b", version: "1", files: .init(download: download, sha256: sum))
        let transport = Recorded()
        transport.pages[download.absoluteString] = vsix
        transport.pages[sum.absoluteString] = Data("\(OpenVSX.sha256(vsix))  a.b-1.vsix\n".utf8)
        let got = try await OpenVSX(transport: transport).download(hit)
        XCTAssertEqual(got, vsix)
        transport.pages[sum.absoluteString] = Data(String(repeating: "0", count: 64).utf8)
        do {
            _ = try await OpenVSX(transport: transport).download(hit)
            XCTFail("a wrong checksum is refused")
        } catch {
            XCTAssertEqual(error as? OpenVSX.Failure, .checksum)
        }
    }
}
