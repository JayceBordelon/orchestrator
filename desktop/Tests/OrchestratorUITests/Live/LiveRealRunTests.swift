import AppKit
import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// A real app under /tmp with its real dev server, through the Preview pane: started on a
/// port of its own, an agent's edit of a component shown with the time from the write to
/// the page showing it, a route file gone to, a build error said and cleared, everything
/// ended after. Skipped unless the folder of the run has `live-app.json`:
///   app      the folder (a copy, it is edited)
///   edit     file:old text:new text, the component edit
///   route    file:path, a route file and the path it should go to
///   name     a name for the pictures
@MainActor
final class LiveRealRunTests: XCTestCase {
    func testARealAppShowsAnAgentsEditLive() throws {
        guard let config = Story.runFolder?.appendingPathComponent("live-app.json"), let data = try? Data(contentsOf: config),
            let env = (try? JSONSerialization.jsonObject(with: data)) as? [String: String], let app = env["app"], let edit = env["edit"]
        else { throw XCTSkip("no app named") }
        let name = env["name"] ?? "app"
        let folder = URL(fileURLWithPath: app)
        let story = Story()
        story.given("\(app), its Preview pane open in a window nobody sees")
        let began = Date()
        let rig = PreviewRig(story, folder: folder, size: NSSize(width: 1100, height: 760), real: true)
        defer {
            rig.close()
            if let port = rig.session.server?.port { story.note("port \(port) after stop answers: \(FreePort.answers(port))") }
        }
        story.wait(for: "the dev server to answer and the first page to be drawn", seconds: 180) { rig.bridge.hasPage || isFailed(rig.session.phase) }
        story.expect(!isFailed(rig.session.phase), "the dev server runs", actual: "\(rig.session.phase) \(rig.session.tail.suffix(15).joined(separator: "\n"))")
        let ready = Date().timeIntervalSince(began)
        story.note("stack \(rig.session.stack.map { "\($0.framework.title), \($0.packageManager?.rawValue ?? "-")" } ?? "?"), page drawn \(Int(ready * 1000)) ms after the pane opened, at \(rig.session.url?.absoluteString ?? "?")")
        Budgets.record("live-\(name)-first-page-s", ready, budget: 60, unit: "s")
        rig.run(1.5)
        rig.picture("real-\(name)-1-before")

        story.when("the agent edits a component: \(edit)")
        let parts = edit.components(separatedBy: ":")
        let file = folder.appendingPathComponent(parts[0])
        let text = try String(contentsOf: file, encoding: .utf8)
        story.expect(text.contains(parts[1]), "the component has the text to change")
        var marked: Double?
        rig.bridge.onMarked = { at, _ in if marked == nil { marked = at } }
        let wrote = Date()
        try text.replacingOccurrences(of: parts[1], with: parts[2]).write(to: file, atomically: false, encoding: .utf8)
        rig.session.take(AgentChange(path: file.path, kind: .wrote, agent: "builder", pane: "p1"))
        var shown: Date?
        story.wait(for: "the page to show the new text", seconds: 30) {
            if rig.script("document.body.innerText.includes(\(Self.quoted(parts[2].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression))))") as? Bool == true { shown = Date() }
            return shown != nil
        }
        let visible = (shown ?? Date()).timeIntervalSince(wrote) * 1000
        story.note("write to page updated: \(Int(visible)) ms (polled every page state, about 10 ms)")
        Budgets.record("live-\(name)-write-to-page-ms", visible, budget: 1500, unit: "ms")
        story.wait(for: "the page to outline what changed", seconds: 3) { marked != nil }
        if let marked {
            story.note("write to marked: \(Int((marked - wrote.timeIntervalSince1970) * 1000)) ms")
            Budgets.record("live-\(name)-write-to-mark-ms", (marked - wrote.timeIntervalSince1970) * 1000, budget: 1500, unit: "ms")
        }
        // The mark of a write, outlined again for its picture (it fades in about two seconds).
        let words = parts[2].replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let pictured = Date()
        rig.bridge.mark(dark: rig.dark, hints: [words], again: true)
        rig.run(0.25)
        rig.picture("real-\(name)-2-after-edit")
        story.note("the picture with the mark took \(Int(Date().timeIntervalSince(pictured) * 1000)) ms")

        if let route = env["route"] {
            let bits = route.components(separatedBy: ":")
            story.when("the agent edits the route file \(bits[0])")
            let routeFile = folder.appendingPathComponent(bits[0])
            let routeText = try String(contentsOf: routeFile, encoding: .utf8)
            try (routeText + "\n// touched\n").write(to: routeFile, atomically: false, encoding: .utf8)
            let target = rig.session.take(AgentChange(path: routeFile.path, kind: .wrote, agent: "builder", pane: "p1"))
            story.note("route of \(bits[0]): \(target)")
            story.wait(for: "the preview to go to \(bits[1])", seconds: 30) { LiveRoute.normalize(rig.session.current ?? "") == bits[1] }
            rig.run(1.0)
            rig.picture("real-\(name)-3-route")
            try routeText.write(to: routeFile, atomically: false, encoding: .utf8)
        }

        story.when("the agent breaks the component's syntax")
        let good = try String(contentsOf: file, encoding: .utf8)
        try (good + "\nexport const broken = (\n").write(to: file, atomically: false, encoding: .utf8)
        rig.session.take(AgentChange(path: file.path, kind: .wrote, agent: "builder", pane: "p1"))
        story.wait(for: "the pane to say the build is broken", seconds: 30) { !rig.session.problems.isEmpty }
        story.note("said: \(rig.session.problems.map(\.title))")
        rig.run(0.8)
        rig.picture("real-\(name)-4-broken")
        story.when("the agent fixes it")
        try good.write(to: file, atomically: false, encoding: .utf8)
        rig.session.take(AgentChange(path: file.path, kind: .wrote, agent: "builder", pane: "p1"))
        story.wait(for: "the problem to go", seconds: 30) { rig.session.problems.isEmpty }
        try text.write(to: file, atomically: false, encoding: .utf8)
        rig.run(1.0)
        let port = rig.session.server?.port
        rig.session.stop()
        if let port { story.wait(for: "the port to be let go after stop", seconds: 10) { !FreePort.answers(port) } }
    }
}

extension LiveRealRunTests {
    static func quoted(_ text: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)!.dropFirst().dropLast().description
    }
}

private func isFailed(_ phase: LiveSession.Phase) -> Bool {
    switch phase {
    case .failed, .nothing: true
    default: false
    }
}
