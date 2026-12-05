import XCTest

/// The app has one place that sends, master.
final class SendTests: XCTestCase {
    /// Every line that can send something to a program. A new one has to be
    /// looked at and added here by hand.
    func testEveryPathThatCanSendInputIsKnown() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let sends = [
            "stream?.input(", "stream?.send(", "send(.input", "send(.mouse", "send(.scroll",
            "send(.clipboardImage", "\"pane.send_text\"", "\"pane.send_keys\"", "\"pane.send_input\"",
            "\"agent.prompt\"", "\"agent.answer\"", "\"agent.send_keys\"", "\"agent.start\"",
        ]
        var found: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.hasPrefix("//"), sends.contains(where: text.contains) {
                    found.append("\(file.lastPathComponent): \(text)")
                }
            }
        }
        XCTAssertEqual(
            found.sorted(),
            [
                // Stop on an agent's page, Command Period there, and the emergency
                // menu. Checked to be working in a fresh snapshot.
                "SessionStore.swift: await perform(\"Stop \\(row.name)\", \"pane.send_keys\", [\"pane_id\": row.id, \"keys\": [\"esc\"]])",
                // Claude Code's Send now and the host's command that removes one waiting
                // message, for the orchestrator only. Refused while it asks something.
                "SessionStore.swift: return await perform(what, \"pane.send_text\", [\"pane_id\": master.paneID, \"text\": keys])",
                // The message the person sends, with the files that go before it. The
                // server refuses while the orchestrator asks something.
                "SessionStore.swift: _ = try await api.call(\"agent.prompt\", params)",
                // Escape and shift tab from the message bar, and nothing else. They are
                // never kept for a connection that is away (review 15).
                "TerminalHost.swift: stream?.input(Data(key.utf8), waits: false)",
                // Behind mayInput: master, or the emergency switch.
                "TerminalHost.swift: stream?.input(Self.bracketed(text))",
                "TerminalHost.swift: stream?.input(data)",
                "TerminalHost.swift: stream?.send(.clipboardImage(ext: \"png\", image))",
                "TerminalHost.swift: stream?.send(.mouse(action, column: column, row: row, modifiers: modifiers(event)))",
                "TerminalHost.swift: stream?.send(.scroll(",
                // The stream itself. Only master keeps keys while it is away.
                "TerminalStream.swift: if !pending.isEmpty { send(.input(pending)) }",
                "TerminalStream.swift: send(.input(data.subdata(in: offset..<end)))",
            ].sorted())
    }
}
