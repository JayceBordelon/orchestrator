import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// Agents write in worktrees of their own. A lane says whose checkout a changed
/// file is in, and which file of the open project it is.
final class LanesTests: XCTestCase {
    private var base = ""

    override func setUpWithError() throws {
        // Under /tmp, which is a link on macOS, so every path here has two spellings.
        base = "/tmp/lanes-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: base) }

    @discardableResult
    private func git(_ folder: String, _ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder, "-c", "user.name=t", "-c", "user.email=t@t.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": base, "GIT_CONFIG_NOSYSTEM": "1"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        try process.run()
        process.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " ")) in \(folder) failed: \(text)")
        return text
    }

    /// A repository `shop` with `src/a.ts`, and worktrees for the branches given.
    private func repository(worktrees: [String]) throws -> String {
        let repo = base + "/shop"
        try FileManager.default.createDirectory(atPath: repo + "/src/api", withIntermediateDirectories: true)
        try "export const a = 1\n".write(toFile: repo + "/src/a.ts", atomically: true, encoding: .utf8)
        try "export const pay = 1\n".write(toFile: repo + "/src/api/pay.ts", atomically: true, encoding: .utf8)
        try git(repo, "init", "-q", "-b", "main")
        try git(repo, "add", ".")
        try git(repo, "commit", "-q", "-m", "first")
        for name in worktrees { try git(repo, "worktree", "add", "-q", "-b", name, base + "/shop-\(name)") }
        return repo
    }

    private var real: String { PathKey.canonical(base) }

    func testAPathIsOneNameHoweverItIsWritten() throws {
        let story = Story()
        story.given("a folder under /tmp with a file, a link to the folder, and a name in another case")
        try FileManager.default.createDirectory(atPath: base + "/Folder/sub", withIntermediateDirectories: true)
        try "x".write(toFile: base + "/Folder/sub/File.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: base + "/link", withDestinationPath: base + "/Folder")
        let expected = real + "/Folder/sub/File.txt"
        story.expect(real.hasPrefix("/private/tmp/"), "the kernel's name for /tmp is /private/tmp", actual: real)
        for (written, what) in [
            (base + "/Folder/sub/File.txt", "through the /tmp link"),
            (real + "/Folder/sub/File.txt", "as the kernel names it"),
            (base + "/Folder/sub/../sub/./File.txt", "with . and .."),
            (base + "/link/sub/File.txt", "through a link to the folder"),
            (base + "//Folder/sub/File.txt", "with a doubled slash"),
        ] {
            story.expect(PathKey.canonical(written), expected, "the path written \(what)")
        }
        let insensitive = FileManager.default.fileExists(atPath: base + "/folder/SUB/file.TXT")
        if insensitive {
            story.expect(PathKey.canonical(base + "/folder/SUB/file.TXT"), expected, "the path written in another case, on a volume that does not tell case apart")
        } else {
            story.note("this volume tells case apart, so another case is another file and is not checked")
        }
        story.then("what is not there keeps its last parts under the folder that is")
        story.expect(PathKey.canonical(base + "/link/sub/new/later.txt"), real + "/Folder/sub/new/later.txt", "a file that is not written yet, through the link")
        story.expect(PathKey.canonical("relative/path"), "relative/path", "a path that is not absolute is left as it is")
        story.expect(PathKey.relative(real + "/Folder/sub", to: real + "/Folder"), "sub", "a folder inside another")
        story.expect(PathKey.relative(real + "/Folder", to: real + "/Folder"), "", "a folder is in itself, at the empty path")
        story.expect(PathKey.relative(real + "/Folder2/x", to: real + "/Folder"), nil, "a folder whose name only begins the same is not inside")
    }

    func testTheWorktreeListOfGitIsRead() {
        let story = Story()
        story.given("the output of git worktree list --porcelain -z: a main checkout, a branch, a detached one")
        let fields = [
            "worktree /repo/shop", "HEAD 1111111111111111111111111111111111111111", "branch refs/heads/main", "",
            "worktree /repo/shop-scout", "HEAD 2222222222222222222222222222222222222222", "branch refs/heads/feature/scout", "",
            "worktree /repo/shop detached", "HEAD 3333333333333333333333333333333333333333", "detached", "",
        ]
        let output = Data(fields.joined(separator: "\0").utf8) + Data([0])
        story.expect(
            Worktrees.parse(output),
            [
                Checkout(path: "/repo/shop", branch: "main", isMain: true),
                Checkout(path: "/repo/shop-scout", branch: "feature/scout", isMain: false),
                Checkout(path: "/repo/shop detached", branch: nil, isMain: false),
            ], "the checkouts, the first one the main one, a branch by its short name, a path with a space whole")
        story.given("a bare repository with one worktree")
        let bare = Data(["worktree /repo/shop.git", "bare", "", "worktree /repo/wt", "HEAD 4", "branch refs/heads/x", ""].joined(separator: "\0").utf8)
        story.expect(Worktrees.parse(bare), [Checkout(path: "/repo/wt", branch: "x", isMain: true)], "the bare folder is no checkout")
        story.expect(Worktrees.parse(Data()), [], "no output is no checkout")
    }

    func testGitIsAskedForTheCheckoutsOfARealRepository() throws {
        let story = Story()
        story.given("a real repository with the worktrees scout and fixer")
        let repo = try repository(worktrees: ["scout", "fixer"])
        story.when("the checkouts are read from a folder inside it")
        let found = Worktrees.read(repo + "/src")
        story.expect(
            found,
            [
                Checkout(path: real + "/shop", branch: "main", isMain: true),
                Checkout(path: real + "/shop-fixer", branch: "fixer", isMain: false),
                Checkout(path: real + "/shop-scout", branch: "scout", isMain: false),
            ], "the three checkouts by their canonical paths, the main one first and the others in git's own order (by name, not by when they were made)")
        story.expect(Worktrees.read(base), [], "a folder that is in no repository has no checkouts")
        story.expect(Worktrees.read(base + "/missing"), [], "a folder that is not there has none")
    }

    func testAnAgentInAWorktreeIsALaneAndOneInTheProjectFolderIsNot() throws {
        let story = Story()
        story.given("the project shop, opened through the /tmp link, with the worktrees scout and fixer")
        let repo = try repository(worktrees: ["scout", "fixer"])
        let checkouts = Worktrees.read(repo)
        let workers = [
            LaneWorker(paneID: "w3:p2", name: "scout", cwd: base + "/shop-scout/src"),
            LaneWorker(paneID: "w3:p3", name: "fixer", cwd: real + "/shop-fixer"),
            LaneWorker(paneID: "w3:p4", name: "inplace", cwd: repo + "/src"),
            LaneWorker(paneID: "w3:p5", name: "elsewhere", cwd: "/usr/bin"),
            LaneWorker(paneID: "w3:p6", name: "nowhere", cwd: nil),
        ]
        story.when("the lanes are made from the checkouts and the folders of five agents")
        let lanes = LaneSet(project: repo, checkouts: checkouts, workers: workers)
        story.expect(lanes.project, real + "/shop", "the project's folder is kept canonical")
        story.expect(
            lanes.lanes,
            [
                Lane(id: "w3:p2", agent: "scout", checkout: real + "/shop-scout", branch: "scout", root: real + "/shop-scout"),
                Lane(id: "w3:p3", agent: "fixer", checkout: real + "/shop-fixer", branch: "fixer", root: real + "/shop-fixer"),
            ], "scout and fixer are lanes. The agent in the project folder, the one outside the repository and the one without a folder are not")
        story.expect(lanes.roots, [real + "/shop-scout", real + "/shop-fixer"], "the folders to watch beside the project's own")
    }

    func testAChangeInALaneIsShownOnTheProjectsPathAndBack() throws {
        let story = Story()
        let repo = try repository(worktrees: ["scout", "fixer"])
        let lanes = LaneSet(
            project: repo, checkouts: Worktrees.read(repo),
            workers: [
                LaneWorker(paneID: "w3:p2", name: "scout", cwd: base + "/shop-scout"),
                LaneWorker(paneID: "w3:p3", name: "fixer", cwd: base + "/shop-fixer"),
            ])
        let scout = try XCTUnwrap(lanes.lane("w3:p2")), fixer = try XCTUnwrap(lanes.lane("w3:p3"))
        story.when("scout writes src/a.ts in its worktree, named through the /tmp link")
        let inScout = lanes.place(of: base + "/shop-scout/src/a.ts")
        story.expect(inScout?.projectPath, real + "/shop/src/a.ts", "it is the project's src/a.ts")
        story.expect(inScout?.lanes.map(\.agent), ["scout"], "and it was changed in scout's lane")
        story.when("fixer writes a file that is not in the project yet")
        let new = lanes.place(of: real + "/shop-fixer/src/api/new.ts")
        story.expect(new?.projectPath, real + "/shop/src/api/new.ts", "it is shown where it would be in the project")
        story.expect(new?.lanes.map(\.agent), ["fixer"], "in fixer's lane")
        story.when("a file of the project itself changes")
        let own = lanes.place(of: repo + "/src/a.ts")
        story.expect(own?.projectPath, real + "/shop/src/a.ts", "it is itself")
        story.expect(own?.lanes.map(\.agent), [], "and in no lane")
        story.expect(lanes.place(of: "/usr/share/dict/words") == nil, true, "a file outside the project and every lane belongs nowhere")
        story.then("the way back gives the lane's own file")
        story.expect(lanes.path(of: repo + "/src/a.ts", in: scout), real + "/shop-scout/src/a.ts", "the project's src/a.ts in scout's lane")
        story.expect(lanes.path(of: real + "/shop", in: fixer), real + "/shop-fixer", "the project's folder in fixer's lane")
        story.expect(lanes.path(of: "/usr/bin/true", in: scout), nil, "a path outside the project has no place in a lane")
        story.then("what the editor shows is what the agent wrote, byte for byte")
        try "export const a = 2 // scout\n".write(toFile: base + "/shop-scout/src/a.ts", atomically: true, encoding: .utf8)
        let lanePath = try XCTUnwrap(lanes.path(of: repo + "/src/a.ts", in: scout))
        story.expect(try String(contentsOfFile: lanePath, encoding: .utf8), "export const a = 2 // scout\n", "the lane's file holds scout's text")
        story.expect(try String(contentsOfFile: repo + "/src/a.ts", encoding: .utf8), "export const a = 1\n", "the project's own file is untouched")
    }

    func testAProjectThatIsAFolderInsideTheRepositoryMapsToTheSameFolderOfTheLane() throws {
        let story = Story()
        story.given("the project is src/api of the repository, and scout works anywhere in its worktree")
        let repo = try repository(worktrees: ["scout"])
        let lanes = LaneSet(project: repo + "/src/api", checkouts: Worktrees.read(repo), workers: [LaneWorker(paneID: "w3:p2", name: "scout", cwd: base + "/shop-scout")])
        story.expect(lanes.lanes.map(\.root), [real + "/shop-scout/src/api"], "the lane's root is the same folder inside scout's checkout")
        story.expect(lanes.place(of: base + "/shop-scout/src/api/pay.ts")?.projectPath, real + "/shop/src/api/pay.ts", "a file of the lane's folder is the project's file")
        story.expect(lanes.place(of: base + "/shop-scout/src/a.ts") == nil, true, "a file of the worktree outside the project's folder is not shown")
    }

    func testTwoAgentsInOneWorktreeShareItsFolderAndAreBothNamed() throws {
        let story = Story()
        let repo = try repository(worktrees: ["scout"])
        let lanes = LaneSet(
            project: repo, checkouts: Worktrees.read(repo),
            workers: [
                LaneWorker(paneID: "w3:p2", name: "scout", cwd: base + "/shop-scout"),
                LaneWorker(paneID: "w3:p7", name: "reviewer", cwd: base + "/shop-scout/src"),
            ])
        story.expect(lanes.roots, [real + "/shop-scout"], "the shared folder is watched once")
        story.expect(lanes.place(of: base + "/shop-scout/src/a.ts")?.lanes.map(\.agent), ["scout", "reviewer"], "a change there is in both lanes, and the journal says who wrote it")
    }

    func testAFolderThatIsNoRepositoryHasNoLanes() {
        let story = Story()
        let lanes = LaneSet(project: base, checkouts: [], workers: [LaneWorker(paneID: "w3:p2", name: "scout", cwd: "/tmp")])
        story.expect(lanes.lanes, [], "no checkouts, no lanes")
        story.expect(lanes.place(of: base + "/a.txt")?.projectPath, real + "/a.txt", "its own files are still its own")
    }

    func testTheLanesAreReadAgainOnlyWhenWhoWorksWhereChanges() {
        let story = Story()
        let one = [LaneWorker(paneID: "w3:p2", name: "scout", cwd: "/a"), LaneWorker(paneID: "w3:p3", name: "fixer", cwd: "/b")]
        story.expect(LaneSet.key(one), LaneSet.key(one.reversed()), "the same agents in another order are the same")
        var moved = one
        moved[1].cwd = "/c"
        story.expect(LaneSet.key(one) == LaneSet.key(moved), false, "an agent that went to another folder is a change")
        story.expect(LaneSet.key(one) == LaneSet.key(Array(one.prefix(1))), false, "an agent that is gone is a change")
    }
}
