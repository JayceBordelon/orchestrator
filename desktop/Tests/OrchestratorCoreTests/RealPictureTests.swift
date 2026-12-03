import XCTest

@testable import OrchestratorCore

/// A picture sent the way the app sends a message reaches a real Claude Code as a
/// picture. Run by hand against a dev runtime whose master pane runs Claude:
/// REAL_PICTURE_DIR names its runtime folder, REAL_PICTURE the picture. Whoever runs
/// it reads the answer in the pane. Skipped without them.
@MainActor
final class RealPictureTests: XCTestCase {
    func testAPictureReachesClaude() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["REAL_PICTURE_DIR"], let picture = environment["REAL_PICTURE"] else {
            throw XCTSkip("set REAL_PICTURE_DIR and REAL_PICTURE")
        }
        let store = SessionStore(location: RuntimeLocation(directory: URL(fileURLWithPath: directory)), launcher: ServerLauncher(binary: nil))
        await store.refresh()
        XCTAssertNotNil(store.master, "the runtime has its orchestrator")
        let told = await store.tellOrchestrator(
            "What word and number are written in this picture, and what color is the circle? One line, no tool.", files: [picture])
        XCTAssertEqual(told, .sent)
    }
}
