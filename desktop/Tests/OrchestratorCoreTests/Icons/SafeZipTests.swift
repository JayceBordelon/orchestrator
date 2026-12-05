import XCTest

@testable import OrchestratorCore

/// A .vsix comes from a network: nothing in it may write outside its folder, grow without
/// end, or be run.
final class SafeZipTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("safe-zip-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func testAPlainZipUnpacksStoredAndDeflated() throws {
        var zip = ZipMaker()
        zip.add("extension/package.json", #"{"name":"x"}"#, deflate: false)
        zip.add("extension/icons/a.svg", String(repeating: "<svg/>", count: 500))
        let names = try SafeZip.extract(zip.make(), to: folder.appendingPathComponent("out")) { _ in true }
        XCTAssertEqual(names, ["extension/package.json", "extension/icons/a.svg"])
        let svg = try String(contentsOf: folder.appendingPathComponent("out/extension/icons/a.svg"), encoding: .utf8)
        XCTAssertEqual(svg.count, 3000)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("out/extension/icons/a.svg").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o644, "never a file that can be run")
    }

    /// UX-12, UX-45: /private/tmp names itself /tmp once it exists, and the entries were
    /// compared before they existed, so every install under /private was refused.
    func testAFolderUnderPrivateOrALinkedFolderUnpacks() throws {
        var zip = ZipMaker()
        zip.add("extension/package.json", "{}")
        zip.add("extension/icons/a.svg", "<svg/>")
        let base = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("safe-zip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let names = try SafeZip.extract(zip.make(), to: base.appendingPathComponent("out")) { _ in true }
        XCTAssertEqual(names, ["extension/package.json", "extension/icons/a.svg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: "/tmp/\(base.lastPathComponent)/out/extension/icons/a.svg"))
        // The same through a link of its own, and through /private of the temporary folder.
        let real = folder.appendingPathComponent("real"), link = folder.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertEqual(try SafeZip.extract(zip.make(), to: link.appendingPathComponent("out")) { _ in true }.count, 2)
        let privateTemp = URL(fileURLWithPath: "/private" + folder.resolvingSymlinksInPath().path.replacingOccurrences(of: "/private", with: ""))
        XCTAssertEqual(try SafeZip.extract(zip.make(), to: privateTemp.appendingPathComponent("out2")) { _ in true }.count, 2)
    }

    func testOnlyWhatTheFilterTakesIsWritten() throws {
        var zip = ZipMaker()
        zip.add("extension/package.json", "{}")
        zip.add("extension/dist/extension.js", "process.exit()")
        zip.add("extension/run.sh", "rm -rf ~")
        zip.add("[Content_Types].xml", "<x/>")
        let names = try SafeZip.extract(zip.make(), to: folder.appendingPathComponent("out"), keep: IconThemeLibrary.keeps)
        XCTAssertEqual(names, ["extension/package.json"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("out/extension/run.sh").path))
    }

    func testNamesThatLeaveTheFolderAreRefusedBeforeAnythingIsWritten() throws {
        for bad in ["../evil.svg", "extension/../../evil.svg", "/etc/evil.svg", "extension\\..\\evil.svg", "C:/evil.svg", "a//b.svg", "./a.svg", "a/\u{1}.svg"] {
            var zip = ZipMaker()
            zip.add("extension/good.svg", "<svg/>")
            zip.add(bad, "<svg/>")
            let out = folder.appendingPathComponent(UUID().uuidString)
            XCTAssertThrowsError(try SafeZip.extract(zip.make(), to: out) { _ in true }, bad) { error in
                guard case .unsafeName = error as? SafeZip.Failure else { return XCTFail("\(bad): \(error)") }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "\(bad): nothing was written")
        }
    }

    func testTwoEntriesOfOneNameAreRefused() throws {
        var zip = ZipMaker()
        zip.add("extension/a.svg", "<svg/>")
        zip.add("extension/A.svg", "<svg/>")
        XCTAssertThrowsError(try SafeZip.entries(zip.make()))
    }

    func testLinksAndEncryptionAreRefused() throws {
        var zip = ZipMaker()
        zip.add(.init(name: "extension/link.svg", data: Data("/etc/passwd".utf8), deflate: false, link: true))
        XCTAssertThrowsError(try SafeZip.entries(zip.make())) { XCTAssertEqual($0 as? SafeZip.Failure, .link("extension/link.svg")) }
        var locked = ZipMaker()
        locked.add(.init(name: "extension/a.svg", data: Data("x".utf8), encrypted: true))
        XCTAssertThrowsError(try SafeZip.entries(locked.make())) { XCTAssertEqual($0 as? SafeZip.Failure, .encrypted("extension/a.svg")) }
    }

    func testSizesAreBounded() throws {
        var limits = SafeZip.Limits()
        limits.entry = 1000
        var big = ZipMaker()
        big.add("extension/a.svg", String(repeating: "x", count: 2000))
        XCTAssertThrowsError(try SafeZip.entries(big.make(), limits: limits)) { XCTAssertEqual($0 as? SafeZip.Failure, .tooBig) }

        // A bomb: it says it unpacks to far more than it could.
        var bomb = ZipMaker()
        bomb.add(.init(name: "extension/a.svg", data: Data("tiny".utf8), deflate: false, claimed: 10_000_000))
        XCTAssertThrowsError(try SafeZip.entries(bomb.make())) { XCTAssertEqual($0 as? SafeZip.Failure, .tooBig) }

        limits = SafeZip.Limits()
        limits.entries = 2
        var many = ZipMaker()
        for n in 0..<3 { many.add("extension/\(n).svg", "<svg/>") }
        XCTAssertThrowsError(try SafeZip.entries(many.make(), limits: limits)) { XCTAssertEqual($0 as? SafeZip.Failure, .tooMany) }

        limits = SafeZip.Limits()
        limits.archive = 10
        XCTAssertThrowsError(try SafeZip.entries(many.make(), limits: limits)) { XCTAssertEqual($0 as? SafeZip.Failure, .tooBig) }
    }

    func testAWrongChecksumOrSizeIsCaught() throws {
        var zip = ZipMaker()
        zip.add(.init(name: "extension/a.svg", data: Data("<svg/>".utf8), crc: 12345))
        XCTAssertThrowsError(try SafeZip.extract(zip.make(), to: folder.appendingPathComponent("out")) { _ in true }) {
            XCTAssertEqual($0 as? SafeZip.Failure, .corrupt("extension/a.svg"))
        }
        var short = ZipMaker()
        short.add(.init(name: "extension/b.svg", data: Data(String(repeating: "ab", count: 100).utf8), claimed: 150))
        XCTAssertThrowsError(try SafeZip.extract(short.make(), to: folder.appendingPathComponent("out2")) { _ in true })
    }

    func testWhatIsNoZipIsSaid() {
        XCTAssertThrowsError(try SafeZip.entries(Data("not a zip at all, just words".utf8))) { XCTAssertEqual($0 as? SafeZip.Failure, .notAZip) }
        XCTAssertThrowsError(try SafeZip.entries(Data())) { XCTAssertEqual($0 as? SafeZip.Failure, .notAZip) }
        var zip = ZipMaker()
        zip.add("extension/a.svg", "<svg/>")
        let cut = zip.make().dropLast(30)
        XCTAssertThrowsError(try SafeZip.entries(Data(cut)))
    }

    func testCRC32() {
        XCTAssertEqual(CRC32.of(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(CRC32.of(Data()), 0)
    }
}
