import XCTest

@testable import OrchestratorCore

/// Reading a VS Code icon theme and finding each file's and folder's picture, in VS Code's order.
final class IconThemeTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("icon-theme-\(UUID().uuidString)").standardizedFileURL
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dist"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A theme whose pictures are named after what they are for.
    func theme(_ extra: String = "") throws -> IconTheme {
        let names = ["file", "folder", "folder-open", "root", "root-open", "src", "src-open", "ts", "dts", "typescript", "json",
                     "package", "workflow", "license", "toml-light", "ts-hc", "readme", "font"]
        var definitions = names.filter { $0 != "font" }.map { "\"\($0)\": { \"iconPath\": \"./../icons/\($0).svg\" }" }
        definitions.append("\"font\": { \"fontCharacter\": \"\\\\E001\" }")
        definitions.append("\"escape\": { \"iconPath\": \"../../../etc/passwd.svg\" }")
        definitions.append("\"script\": { \"iconPath\": \"./../icons/run.sh\" }")
        let json = """
        {
          // VS Code reads comments and trailing commas.
          "iconDefinitions": { \(definitions.joined(separator: ",\n")), },
          "file": "file", "folder": "folder", "folderExpanded": "folder-open",
          "rootFolder": "root", "rootFolderExpanded": "root-open",
          "fileExtensions": { "ts": "ts", "d.ts": "dts", "json": "json", "sh": "script", "passwd": "escape", "woff": "font" },
          "fileNames": { "Package.json": "package", "LICENSE": "license", ".github/ci.yml": "workflow" },
          "languageIds": { "typescript": "typescript", "markdown": "readme", "toml": "json" },
          "folderNames": { "src": "src" },
          "folderNamesExpanded": { "src": "src-open" },
          "light": { "languageIds": { "toml": "toml-light" } },
          "highContrast": { "fileExtensions": { "ts": "ts-hc" } },
          \(extra)
        }
        """
        let file = root.appendingPathComponent("dist/theme.json")
        try Data(json.utf8).write(to: file)
        return try IconTheme.load(file: file, root: root)
    }

    func name(_ url: URL?) -> String? { url?.deletingPathExtension().lastPathComponent }

    func testAWholeNameComesFirstAndCaseDoesNotMatter() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("package.json")), "package", "a name wins over its extension json")
        XCTAssertEqual(name(theme.file("PACKAGE.JSON")), "package")
        XCTAssertEqual(name(theme.file("license")), "license")
        XCTAssertEqual(name(theme.file("other.json")), "json")
    }

    func testANameWithItsFolder() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("ci.yml", parent: ".github")), "workflow")
        XCTAssertEqual(name(theme.file("ci.yml", parent: "docs")), "file", "only in that folder")
    }

    func testTheLongestExtensionComesFirst() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("index.d.ts")), "dts")
        XCTAssertEqual(name(theme.file("index.ts")), "ts")
        XCTAssertEqual(IconTheme.extensions("a.d.ts"), ["d.ts", "ts"])
        XCTAssertEqual(IconTheme.extensions(".eslintrc.json"), ["eslintrc.json", "json"])
        XCTAssertEqual(IconTheme.extensions("Makefile"), [])
        XCTAssertEqual(IconTheme.extensions("a."), [])
    }

    func testTheLanguageWhenNoExtensionMatches() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("view.mts")), "typescript", "mts is TypeScript by its language")
        XCTAssertEqual(name(theme.file("README.md")), "readme")
    }

    func testTheThemesFileLast() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("notes")), "file")
        XCTAssertEqual(name(theme.file("data.xyz")), "file")
    }

    func testFoldersOpenAndClosed() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.folder("src", open: false)), "src")
        XCTAssertEqual(name(theme.folder("SRC", open: true)), "src-open")
        XCTAssertEqual(name(theme.folder("docs", open: false)), "folder")
        XCTAssertEqual(name(theme.folder("docs", open: true)), "folder-open")
        XCTAssertEqual(name(theme.folder("docs", open: true, root: true)), "root-open")
        XCTAssertEqual(name(theme.folder("src", open: false, root: true)), "src", "a named folder wins over the root's picture")
    }

    func testAnOpenFolderWithoutAnOpenPictureTakesTheClosedOne() throws {
        let file = root.appendingPathComponent("dist/small.json")
        try Data(#"{ "iconDefinitions": { "f": { "iconPath": "../icons/f.svg" } }, "folder": "f" }"#.utf8).write(to: file)
        let theme = try IconTheme.load(file: file, root: root)
        XCTAssertEqual(name(theme.folder("x", open: true)), "f")
        XCTAssertNil(theme.file("a.ts"), "no file picture, so ours stands in")
    }

    func testLightAndHighContrastWinOverTheBase() throws {
        let theme = try theme()
        XCTAssertEqual(name(theme.file("Cargo.toml", variant: .light)), "toml-light")
        XCTAssertEqual(name(theme.file("Cargo.toml", variant: .dark)), "json")
        XCTAssertEqual(name(theme.file("a.ts", variant: .highContrast)), "ts-hc")
        XCTAssertEqual(name(theme.file("a.ts", variant: .light)), "ts", "light has no ts of its own, so the base's")
    }

    func testOnlySVGAndPNGInsideTheExtensionAndFontIconsAreLeftOut() throws {
        let theme = try theme()
        XCTAssertNil(theme.icons["escape"], "a path out of the extension is refused")
        XCTAssertNil(theme.icons["script"], "only pictures")
        XCTAssertNil(theme.icons["font"])
        XCTAssertEqual(theme.fontIcons, 1)
        XCTAssertEqual(name(theme.file("a.passwd")), "file", "an icon that was refused counts as missing")
        XCTAssertEqual(name(theme.file("a.woff")), "file")
        for url in theme.icons.values { XCTAssertTrue(url.path.hasPrefix(root.path + "/"), url.path) }
    }

    func testWhatIsNotAThemeIsSaid() throws {
        let file = root.appendingPathComponent("dist/bad.json")
        try Data("{ not json".utf8).write(to: file)
        XCTAssertThrowsError(try IconTheme.load(file: file, root: root))
        try Data(#"{ "colors": {} }"#.utf8).write(to: file)
        XCTAssertThrowsError(try IconTheme.load(file: file, root: root)) { XCTAssertEqual($0 as? IconTheme.Failure, .notATheme) }
    }

    func testJSONCKeepsStringsAndDropsComments() throws {
        let text = #"{ "a": "x // not a comment", /* gone */ "b": [1, 2,], "c": "/* kept */", }"#
        let object = try JSONSerialization.jsonObject(with: JSONC.plain(Data(text.utf8))) as? [String: Any]
        XCTAssertEqual(object?["a"] as? String, "x // not a comment")
        XCTAssertEqual(object?["c"] as? String, "/* kept */")
        XCTAssertEqual(object?["b"] as? [Int], [1, 2])
    }

    func testLanguages() {
        XCTAssertEqual(LanguageIds.of("a.ts"), "typescript")
        XCTAssertEqual(LanguageIds.of("A.TSX"), "typescriptreact")
        XCTAssertEqual(LanguageIds.of("Dockerfile"), "dockerfile")
        XCTAssertEqual(LanguageIds.of(".env.local"), "dotenv")
        XCTAssertNil(LanguageIds.of("notes"))
        XCTAssertNil(LanguageIds.of(".ts"), "a dotfile is no extension")
    }

    /// The theme that is built in, read as the app reads it.
    func testMaterialIconThemeAsBuiltIn() throws {
        let vendor = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("vendor/material-icon-theme")
        let started = Date()
        let theme = try IconTheme.load(file: vendor.appendingPathComponent("dist/material-icons.json"), root: vendor)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "it reads in well under a second")
        XCTAssertGreaterThan(theme.icons.count, 1000)
        let expect: [(String, String?, String)] = [("index.ts", nil, "typescript"), ("App.swift", nil, "swift"), ("package.json", nil, "nodejs"),
                                                   ("Cargo.toml", nil, "toml"), ("README.md", nil, "readme"), ("main.rs", nil, "rust"),
                                                   ("index.d.ts", nil, "typescript-def"), ("Dockerfile", nil, "docker"), ("notes", nil, "file")]
        for (file, parent, picture) in expect {
            XCTAssertEqual(name(theme.file(file, parent: parent)), picture, file)
        }
        XCTAssertEqual(name(theme.folder("src", open: false)), "folder-src")
        XCTAssertEqual(name(theme.folder("src", open: true)), "folder-src-open")
        XCTAssertEqual(name(theme.folder("anything", open: true)), "folder-open")
        for url in theme.icons.values { XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent) }
    }
}
