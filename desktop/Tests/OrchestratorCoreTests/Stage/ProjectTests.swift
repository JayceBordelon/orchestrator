import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// A project's folder, its tree, the text of its files, and finding a file by name.
final class ProjectTests: XCTestCase {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("project-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ root: URL, _ name: String, _ data: Data = Data("x\n".utf8)) throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func testAProjectIsAFolderThatIsThereAndAFileOrNothingIsRefusedInWords() throws {
        let story = Story()
        let root = try folder()
        try write(root, "a.txt")
        story.given("a folder, a file in it, and a path where nothing is")
        story.expect(Project.refusal(root.path), nil, "a folder that is there can be opened")
        let file = try XCTUnwrap(Project.refusal(root.appendingPathComponent("a.txt").path), "a file must be refused")
        story.expect(file.contains("is a file"), "a file is refused, and the words say it is a file", actual: file)
        let missing = try XCTUnwrap(Project.refusal(root.appendingPathComponent("nothing").path), "a missing folder must be refused")
        story.expect(missing.contains("There is no folder"), "a missing folder is refused, and the words say it is not there", actual: missing)
    }

    func testAPathIsSaidFromTheProjectsRoot() throws {
        let story = Story()
        let project = Project(root: URL(fileURLWithPath: "/Users/me/Code/shop"))
        story.expect(project.name, "shop", "the project is named after its folder")
        story.expect(project.relative("/Users/me/Code/shop/src/cart.ts"), "src/cart.ts", "a file inside is said from the root")
        story.expect(project.relative("/Users/me/Code/shopping/a.ts"), "/Users/me/Code/shopping/a.ts", "a file of a folder that only starts the same is not inside")
        story.expect(project.relative("/etc/hosts"), "/etc/hosts", "a file outside keeps its whole path")
    }

    func testAFolderListsFoldersFirstThenFilesByNameAndNeverGitsOwn() throws {
        let story = Story()
        let root = try folder()
        for name in ["b.txt", "a10.txt", "a2.txt", "Zeta/z.txt", "alpha/a.txt", ".git/HEAD", ".DS_Store", ".env", "node_modules/x/index.js"] { try write(root, name) }
        story.given("a folder with files, folders, a .git folder, a .DS_Store and a hidden .env")
        story.when("it is listed")
        let entries = try XCTUnwrap(FileTree.list(root.path))
        story.expect(entries.map(\.name), ["alpha", "node_modules", "Zeta", ".env", "a2.txt", "a10.txt", "b.txt"],
            "folders first, then files, each by name as the Finder sorts, without .git and .DS_Store")
        story.expect(entries.map(\.isFolder), [true, true, true, false, false, false, false], "each entry knows whether it is a folder")
        story.expect(FileTree.list(root.appendingPathComponent("nothing").path) == nil, "a folder that is not there gives nil, not an empty list", actual: "a list")
    }

    func testALinkToAFolderIsShownAndNotFollowed() throws {
        let story = Story()
        let root = try folder()
        try write(root, "real/a.txt")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: root.appendingPathComponent("real").path)
        story.given("a folder and a link to it beside it")
        let entries = try XCTUnwrap(FileTree.list(root.path))
        story.expect(entries.map { "\($0.name):\($0.isFolder)" }, ["real:true", "link:false"], "the link is an entry of its own and no folder to walk into, so a loop of links can not hang the tree")
    }

    func testTheRowsInSightAreTheOpenFoldersAndWhatIsInThem() {
        let story = Story()
        func entry(_ path: String, _ folder: Bool) -> FileEntry { FileEntry(path: path, name: (path as NSString).lastPathComponent, isFolder: folder) }
        let known = [
            "/p": [entry("/p/src", true), entry("/p/tests", true), entry("/p/README.md", false)],
            "/p/src": [entry("/p/src/api", true), entry("/p/src/cart.ts", false)],
            "/p/src/api": [entry("/p/src/api/checkout.ts", false)],
            "/p/tests": [entry("/p/tests/cart.test.ts", false)],
        ]
        story.given("a tree of three levels")
        story.when("nothing is open")
        story.expect(FileTree.rows(root: "/p", open: [], known: known).map { "\($0.depth) \($0.entry.name)" }, ["0 src", "0 tests", "0 README.md"], "only the root's entries are rows")
        story.when("src and src/api are open")
        let rows = FileTree.rows(root: "/p", open: ["/p/src", "/p/src/api"], known: known)
        story.expect(rows.map { "\($0.depth) \($0.entry.name)\($0.isOpen ? " open" : "")" },
            ["0 src open", "1 api open", "2 checkout.ts", "1 cart.ts", "0 tests", "0 README.md"], "each open folder is followed by what is in it, one level deeper")
        story.when("a folder is open whose content is not read yet")
        story.expect(FileTree.rows(root: "/p", open: ["/p/tests", "/p/unread"], known: known).map(\.entry.name), ["src", "tests", "cart.test.ts", "README.md"], "it adds no rows and breaks nothing")
        story.expect(FileTree.folders(to: "/p/src/api/checkout.ts", root: "/p"), ["/p/src", "/p/src/api"], "the folders on the way to a file, outermost first")
        story.expect(FileTree.folders(to: "/other/a.ts", root: "/p"), [], "a file outside the project has no way")
    }

    func testOnlyTextIsReadAndEveryOtherFileIsRefusedWithItsReason() throws {
        let story = Story()
        let root = try folder()
        try write(root, "plain.txt", Data("héllo 世界 🚀\n".utf8))
        try write(root, "empty.txt", Data())
        try write(root, "binary.bin", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02]))
        try write(root, "latin.txt", Data([0x63, 0x61, 0x66, 0xE9]))
        try write(root, "large.txt", Data(count: FileText.most + 1))
        try write(root, "atlimit.txt", Data(repeating: 0x61, count: FileText.most))
        story.given("a text file, an empty file, a binary file, a file that is no UTF-8, a file over 2 MB and one of exactly 2 MB")
        story.expect(FileText.read(root.appendingPathComponent("plain.txt").path), .text("héllo 世界 🚀\n"), "text is read as it is, with every character")
        story.expect(FileText.read(root.appendingPathComponent("empty.txt").path), .text(""), "an empty file is empty text")
        func refused(_ name: String, _ word: String) {
            guard case let .refused(why) = FileText.read(root.appendingPathComponent(name).path) else {
                story.expect(false, "\(name) is refused", actual: "it was read as text")
                return
            }
            story.expect(why.contains(word), "\(name) is refused, and the reason says \"\(word)\"", actual: why)
        }
        refused("binary.bin", "not text")
        refused("latin.txt", "not text")
        refused("large.txt", "more than the editor opens")
        refused("nothing.txt", "not there")
        refused(".", "not a file")
        guard case .text = FileText.read(root.appendingPathComponent("atlimit.txt").path) else {
            story.expect(false, "a file of exactly 2 MB is read", actual: "it was refused")
            return
        }
        story.then("a file of exactly 2 MB is still read")
    }

    func testAFileIsFoundByAFewLettersOfItsNameBestFitFirst() {
        let story = Story()
        let paths = [
            "src/cart.ts", "src/api/checkout.ts", "src/types.ts", "tests/cart.test.ts", "docs/carthage.md", "README.md", "src/components/CartView.tsx",
            "scripts/release/make-catalog.sh",
        ]
        story.given("\(paths.count) paths of a project")
        func top(_ query: String, _ count: Int = 3) -> [String] { Fuzzy.rank(query, in: paths, limit: count).map(\.path) }
        story.expect(top("cart", 4), ["src/cart.ts", "docs/carthage.md", "tests/cart.test.ts", "src/components/CartView.tsx"], "\"cart\": the name that starts with it and is shortest comes first")
        story.expect(top("cv", 1), ["src/components/CartView.tsx"], "\"cv\": the capitals of a name count as starts of words")
        story.expect(top("apich", 1), ["src/api/checkout.ts"], "\"apich\": letters may run over folder and name")
        story.expect(top("READ", 1), ["README.md"], "the case of the letters does not matter")
        story.expect(top("ca rt", 1), ["src/cart.ts"], "a space in the query is passed over")
        story.expect(top("zzz"), [], "letters that are in no path find nothing")
        story.expect(top("", 3), Array(paths.prefix(3)), "with no letters the paths come as they are")
        story.expect(Fuzzy.score(Array("trac".utf8), Array("src/cart.ts".utf8)), nil, "letters out of order do not fit")
    }

    func testFiftyThousandPathsAreRankedFastEnoughToTypeAgainst() {
        let story = Story()
        let paths = (0..<50_000).map { "packages/module\($0 % 400)/src/components/File\($0)View.tsx" }
        story.given("50,000 paths")
        let began = Date()
        let found = Fuzzy.rank("file4999v", in: paths, limit: 12)
        let ms = Date().timeIntervalSince(began) * 1000
        story.note("ranking took \(String(format: "%.1f", ms)) ms")
        story.expect(found.first?.path, "packages/module199/src/components/File4999View.tsx", "the one that fits best is first")
        story.expect(ms < 250, "ranking 50,000 paths takes under 250 ms in a debug build, off the main thread", actual: "\(ms) ms")
    }

    func testTheFilesOfAProjectAreWhatGitTracksAndWhatIsNewAndNotIgnored() throws {
        let story = Story()
        let root = try folder()
        for name in ["src/a.ts", "src/b.ts", "README.md", "node_modules/x/index.js", "dist/out.js", ".gitignore"] { try write(root, name, Data(name == ".gitignore" ? "dist/\nnode_modules/\n".utf8 : "x\n".utf8)) }
        story.given("a folder without git: the heavy folders are left out by name")
        story.expect(FileIndex.list(root.path), [".gitignore", "README.md", "dist/out.js", "src/a.ts", "src/b.ts"].filter { !$0.hasPrefix("dist/") }, "node_modules and dist are not walked")
        story.when("it becomes a git repository with one file added")
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        }
        try git("init", "-q")
        try git("add", "src/a.ts")
        story.expect(Set(FileIndex.list(root.path)), [".gitignore", "README.md", "src/a.ts", "src/b.ts"], "tracked and new files are there, what .gitignore names is not")
    }
}
