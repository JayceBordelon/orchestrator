import XCTest

@testable import OrchestratorCore

/// What dev servers print, turned into one plain sentence, and cleared when it builds again.
final class ServerOutputTests: XCTestCase {
    let root = URL(fileURLWithPath: "/tmp/orch-live-app")

    func read(_ text: String) -> ServerOutput {
        var output = ServerOutput(root: root)
        output.take(text)
        return output
    }

    func testViteMissingImport() {
        let output = read(
            """
            \u{1B}[2m10:02:11 PM\u{1B}[22m \u{1B}[31m\u{1B}[1m[vite]\u{1B}[22m\u{1B}[39m \u{1B}[31mInternal server error: Failed to resolve import "./Buton" from "src/App.tsx". Does the file exist?\u{1B}[39m
              Plugin: vite:import-analysis
              File: /tmp/orch-live-app/src/App.tsx:3:19
              1  |  import { useState } from "react";
              3  |  import Button from "./Buton";

            """)
        XCTAssertEqual(output.problem?.title, "Can't find ./Buton, imported in src/App.tsx")
        XCTAssertEqual(output.problem?.file, "src/App.tsx")
        XCTAssertEqual(output.problem?.line, 3)
        XCTAssertEqual(output.problem?.source, .build)
        XCTAssertFalse(output.problem?.detail.contains("\u{1B}") ?? true, "no color codes reach the page")
    }

    func testViteSyntaxErrorAndItsEnd() {
        var output = read(
            """
            10:03:00 PM [vite] Pre-transform error: /tmp/orch-live-app/src/App.tsx: Unexpected token (12:4)
              10 | export default function App() {
              11 |   return (
            > 12 |     <div>>

            """)
        XCTAssertEqual(output.problem?.title, "Syntax error in src/App.tsx, line 12")
        output.take("10:03:04 PM [vite] (client) hmr update /src/App.tsx\n")
        XCTAssertNil(output.problem, "the next good build clears it")
    }

    func testNextModuleNotFoundAndCompiled() {
        var output = read(
            """
             ⨯ ./app/page.tsx:2:1
            Module not found: Can't resolve '@/components/Heor'
              1 | import Link from "next/link";
            > 2 | import Hero from "@/components/Heor";

            https://nextjs.org/docs/messages/module-not-found

            """)
        XCTAssertEqual(output.problem?.title, "Can't find @/components/Heor, imported in app/page.tsx")
        XCTAssertEqual(output.problem?.line, 2)
        output.take(" ✓ Compiled / in 240ms\n")
        XCTAssertNil(output.problem)
    }

    func testNextRuntimeErrorAndTypeErrors() {
        XCTAssertEqual(
            read(" ⨯ ReferenceError: count is not defined\n    at Page (app/page.tsx:7:12)\n\n").problem?.title,
            "count is not defined in app/page.tsx, line 7")
        XCTAssertEqual(
            read("src/App.tsx(4,7): error TS2322: Type 'string' is not assignable to type 'number'.\n").problem?.title,
            "Type error in src/App.tsx, line 4: Type 'string' is not assignable to type 'number'.")
    }

    func testOrdinaryLinesAreNoProblemAndTheAddressIsHeard() {
        let output = read(
            """

              VITE v6.0.3  ready in 312 ms

              ➜  Local:   http://127.0.0.1:52811/
              ➜  press h + enter to show help
            """ + "\n")
        XCTAssertNil(output.problem)
        XCTAssertEqual(output.said?.absoluteString, "http://127.0.0.1:52811/")
        XCTAssertEqual(read("Error: listen EADDRINUSE: address already in use 127.0.0.1:5173\n").portTaken, true)
        XCTAssertEqual(read("Port 5173 is in use, trying another one...\n").portTaken, true)
    }

    func testALineSplitAcrossChunksIsReadWhole() {
        var output = ServerOutput(root: root)
        output.take("[vite] Internal server error: Failed to resolve imp")
        XCTAssertNil(output.problem)
        output.take("ort \"x\" from \"src/a.tsx\".\n\n")
        XCTAssertEqual(output.problem?.title, "Can't find x, imported in src/a.tsx")
    }

    func testTheTailKeepsTheLastLinesOnly() {
        var output = ServerOutput(root: root)
        output.take((0..<1000).map { "line \($0)" }.joined(separator: "\n") + "\n")
        XCTAssertEqual(output.tail.count, ServerOutput.tailMost)
        XCTAssertEqual(output.tail.last, "line 999")
        XCTAssertEqual(ServerOutput.clean("50%\r100% done\u{1B}[0m"), "100% done")
    }
}
