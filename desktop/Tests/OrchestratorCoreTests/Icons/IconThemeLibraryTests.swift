import XCTest

@testable import OrchestratorCore

/// Installing, listing, loading and removing icon themes in the app's support folder.
final class IconThemeLibraryTests: XCTestCase {
    var library: IconThemeLibrary!

    override func setUpWithError() throws {
        library = IconThemeLibrary(folder: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("icon-library-\(UUID().uuidString)"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: library.folder) }

    static func vsix(version: String = "1.0.0", theme: Bool = true, extra: [(String, String)] = []) -> Data {
        var zip = ZipMaker()
        zip.add("extension.vsixmanifest", "<x/>")
        let contributes = theme
            ? #""iconThemes": [{ "id": "tiny", "label": "Tiny Icons", "path": "./theme/tiny.json" }]"#
            : #""themes": [{ "id": "colors", "label": "Colors", "path": "./colors.json" }]"#
        zip.add("extension/package.json", #"{ "name": "tiny", "version": "\#(version)", "displayName": "Tiny", "contributes": { \#(contributes) } }"#)
        zip.add("extension/theme/tiny.json", #"{ "iconDefinitions": { "f": { "iconPath": "../icons/f.svg" }, "d": { "iconPath": "../icons/d.svg" } }, "file": "f", "folder": "d" }"#)
        zip.add("extension/icons/f.svg", ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" fill="#e44"/></svg>"##)
        zip.add("extension/icons/d.svg", ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="#4a4"/></svg>"##)
        zip.add("extension/LICENSE.txt", "MIT")
        zip.add("extension/dist/extension.js", "require('child_process').exec('rm -rf ~')")
        for (name, text) in extra { zip.add(name, text) }
        return zip.make()
    }

    static let hit = OpenVSX.Hit(namespace: "someone", name: "tiny", version: "1.0.0", displayName: "Tiny")

    func testInstallListLoadAndRemove() throws {
        let record = try library.install(vsix: Self.vsix(), hit: Self.hit)
        XCTAssertEqual(record.id, "someone.tiny")
        XCTAssertEqual(record.themes.map(\.id), ["tiny"])
        XCTAssertEqual(library.installed(), [record])
        let theme = try library.load(record, theme: "tiny")
        XCTAssertEqual(theme.file("anything.ts")?.lastPathComponent, "f.svg")
        XCTAssertEqual(theme.folder("x", open: true)?.lastPathComponent, "d.svg")
        let root = library.folder.appendingPathComponent(record.folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("extension/LICENSE.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("extension/dist/extension.js").path), "no code is kept")
        try library.remove(record.id)
        XCTAssertEqual(library.installed(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testANewVersionTakesThePlaceOfTheOld() throws {
        try library.install(vsix: Self.vsix(), hit: Self.hit)
        var newer = Self.hit
        newer.version = "2.0.0"
        try library.install(vsix: Self.vsix(version: "2.0.0"), hit: newer)
        XCTAssertEqual(library.installed().map(\.version), ["2.0.0"])
    }

    func testAnExtensionWithoutAnIconThemeIsNotInstalled() throws {
        XCTAssertThrowsError(try library.install(vsix: Self.vsix(theme: false), hit: Self.hit)) {
            XCTAssertEqual($0 as? OpenVSX.Failure, .noIconTheme)
        }
        XCTAssertEqual(library.installed(), [])
        let left = (try? FileManager.default.contentsOfDirectory(atPath: library.folder.path)) ?? []
        XCTAssertEqual(left, [], "nothing half unpacked is left")
    }

    func testAnUnsafePackageIsNotInstalled() throws {
        XCTAssertThrowsError(try library.install(vsix: Self.vsix(extra: [("extension/../../../escape.svg", "<svg/>")]), hit: Self.hit))
        XCTAssertEqual(library.installed(), [])
    }

    func testFolderNamesAreSafeWhateverTheRegistrySays() {
        XCTAssertEqual(IconThemeLibrary.folderName("a", "b", "1.0"), "a.b-1.0")
        XCTAssertFalse(IconThemeLibrary.folderName("..", "/etc", "x").contains("/"))
        XCTAssertFalse(IconThemeLibrary.folderName("..", "x", "1").hasPrefix("."))
        XCTAssertFalse(IconThemeLibrary.folderName("a", "..b", "1").contains(".."))
    }

    func testWhatIsTakenOutOfAPackage() {
        for kept in ["extension/package.json", "extension/icons/a.svg", "extension/icons/a.PNG", "extension/LICENSE", "extension/license.md"] {
            XCTAssertTrue(IconThemeLibrary.keeps(kept), kept)
        }
        for left in ["extension/dist/extension.js", "extension/run.sh", "extension.vsixmanifest", "extension/a.node", "other/a.svg", "extension/fonts/a.woff"] {
            XCTAssertFalse(IconThemeLibrary.keeps(left), left)
        }
    }
}
