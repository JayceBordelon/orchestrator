import Foundation

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The same numbers for the same seed, on every Mac.
struct Seeded: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func pick<T>(_ from: [T]) -> T { from[Int(next() % UInt64(from.count))] }
    mutating func below(_ count: Int) -> Int { Int(next() % UInt64(max(count, 1))) }
    mutating func chance(_ share: Double) -> Bool { Double(next() % 10_000) < share * 10_000 }
}

/// Texts as they come from people, from Claude Code and from its tools.
enum Sample {
    static let names = [
        "renderer", "docs", "tests", "audit", "lint", "bench", "Tests", "TESTS", "types", "release-candidate", "x", "",
        "fix/sidebar-rendering", "swe-pro-verified-batch-07", "fitness-race",
        "investigate-intermittent-websocket-reconnect-failures-on-ios-when-backgrounded-for-an-hour",
        "Internationalization", "AuthenticationServiceIntegrationTests", "日本語の名前", "مراجع-الكود", "👩‍👩‍👧‍👦 family", "🏴󠁧󠁢󠁥󠁮󠁧󠁿 england",
        "e\u{301}\u{302}\u{303}\u{304}clair", "a\u{200B}b\u{200D}c", "tab\tname", "   ", "\u{202E}reversed",
    ]

    static let sentences = [
        "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width.",
        "No race found.", "48 keys written", "Done.", "2 of 4,060 failed", "0 of 0", "999", "1000000000 rows in 10^9 ns",
        "I rewrote `TerminalHost.layout` in desktop/Sources/OrchestratorUI/TerminalHost.swift:355 and reran the gate, everything passes now except testTheWorldIsCheap.",
        "Implementing the authentication middleware", "Reading /Users/someone/Library/Application Support/Very Long Folder/config.json",
        "error: could not parse session.json at line 4, column 17: expected `,` or `}`", "https://example.com/a/very/long/path?with=query&and=more#fragment",
        "الملف جاهز للمراجعة الآن وكل الاختبارات ناجحة", "すべてのテストが成功しました。次はドキュメントを更新します。", "👩‍👩‍👧‍👦🚀🏳️‍🌈🇩🇪🇯🇵 shipped",
        "Pneumonoultramicroscopicsilicovolcanoconiosis is one word", "Donaudampfschifffahrtselektrizitätenhauptbetriebswerkbauunterbeamtengesellschaft",
        "x", "--dangerously-skip-permissions --model claude-opus-5-5", "Z͑ͫ̓ͪ̂ͫ̽͏̴̙̤̞͉͚̯̞̠͍A̴̵̜̰͔ͫ͗͢L", "a\u{200B}\u{200B}\u{FEFF}b",
    ]

    static let tools = [
        "Bash(cargo nextest run --workspace --all-features -- --nocapture)", "Read(src/client/shell/board.rs)",
        "Edit(desktop/Sources/OrchestratorUI/StageView.swift)", "Grep(fn board_shown)", "WebFetch(https://example.com)", "Task(Look for races)",
        "mcp__plugin_vercel_vercel__get_runtime_errors(project)", "TodoWrite()",
    ]

    static let spinners = ["Brewing", "Cogitating", "Compacting conversation", "Editing src/main.rs", "Flibbertigibbeting"]

    static func name(_ random: inout Seeded) -> String {
        random.chance(0.06) ? String(repeating: random.pick(["n", "long-name-", "W", "日"]), count: 20 + random.below(40)) : random.pick(names)
    }

    static func said(_ random: inout Seeded) -> String {
        switch random.below(12) {
        case 0: String(repeating: "x", count: 400)
        case 1: (0..<(20 + random.below(60))).map { _ in "word" }.joined(separator: " ")
        case 2: (0..<3).map { _ in random.pick(sentences) }.joined(separator: " ")
        default: random.pick(sentences)
        }
    }

    static func question(_ random: inout Seeded) -> [String] {
        let count = random.pick([1, 1, 2, 4, 12, 40])
        return (0..<count).map { line in
            random.chance(0.3) ? "  " + random.pick(tools) : "\(random.pick(sentences))\(line == count - 1 ? "?" : "")"
        }
    }

    static func options(_ random: inout Seeded) -> [String] {
        (0..<random.pick([2, 3, 3, 4, 9, 12])).map { index in
            random.pick(["Yes", "No", "Yes, and do not ask again for cargo nextest in \(index)", random.pick(sentences)])
        }
    }

    static func prompt(_ random: inout Seeded) -> String {
        random.pick([
            "Fix it", "Run the full suite against the new renderer. Then report.", "", "# Goal\nMake it fast.\n\n- one\n- two",
            String(repeating: "Please look at this without a stop ", count: 40), "修正してください。", random.pick(sentences),
        ])
    }

    /// What a program prints, by kind. All of it is drawn by the real terminal.
    static func output(_ random: inout Seeded, columns: Int = 100) -> String {
        let esc = "\u{1b}["
        switch random.below(17) {
        case 0: // a table that is wider than the pane
            let cells = (0..<14).map { "column \($0) with words" }
            return "┌" + cells.map { String(repeating: "─", count: $0.count + 2) }.joined(separator: "┬") + "┐\n│ "
                + cells.joined(separator: " │ ") + " │\n"
        case 1: return (0..<20).map { $0 % 3 == 0 ? "\(esc)31m- old line \($0)\(esc)0m" : "\(esc)48;2;20;60;40m+ new line \($0)\(esc)0m" }.joined(separator: "\n") + "\n"
        case 2: return (0...100).map { "\r\(esc)K[" + String(repeating: "#", count: $0 / 4) + "] \($0)%" }.joined() + "\n"
        case 3: return "✻✳✶✢✽".map { "\r\(esc)K\($0) Brewing… (3s)" }.joined() + "\n"
        case 4: return (0..<24).map { "\(esc)38;2;\($0 * 10);\(255 - $0 * 10);128m██" }.joined() + "\(esc)0m\n"
        case 5: return "\u{1b}]8;;https://example.com/\(String(repeating: "long/", count: 40))\u{1b}\\a link\u{1b}]8;;\u{1b}\\ after\n"
        case 6: return "👩‍👩‍👧‍👦 🏳️‍🌈 🇩🇪🇯🇵 👍🏽 ﷽ 日本語 한국어 e\u{301}\u{302} مرحبا بالعالم שלום \u{202E}abc\u{202C}\n"
        case 7: return "a\tb\tc\r\nCRLF\r\n\u{7}\u{8}\u{0}\u{b}\u{c}bell\n"
        case 8: return String(repeating: "x", count: 5000) + "\n"
        case 9: return (0..<200).map { "line \($0) " + String(repeating: "flood ", count: 14) }.joined(separator: "\n") + "\n"
        case 10: return "thread 'main' panicked at src/board.rs:41:9:\nindex out of bounds: the len is 0 but the index is 999\n   0: std::panicking::begin_panic\n             at /rustc/x/library/std/src/panicking.rs:697:5\n"
        case 11: return "\(esc)4:3m\(esc)58;2;255;0;0mcurly\(esc)0m \(esc)1;3;4;9;7mall\(esc)0m \(esc)2mfaint\(esc)0m \(esc)8mhidden\(esc)0m\n"
        case 12: return "\(esc)?1049h\(esc)2J\(esc)Halternate screen\(esc)?1049lback\n"
        case 13: return "[Image #1] [Image #2 (PNG 2560x1440)]\n"
        case 14: return "fn main() -> Result<(), Box<dyn Error>> {\n    let x: Vec<_> = (0..10).map(|i| i * 2).collect()\n}\n"
        case 15: return ""
        default: return (0..<random.below(6)).map { _ in "⏺ " + random.pick(sentences) }.joined(separator: "\n") + "\n"
        }
    }
}

/// A screen of Claude Code as the runtime's detector reads it. Prose is wrapped
/// by words to the program's width and goes on with two spaces, as it does there.
enum ClaudeScreen {
    static func wrapped(_ text: String, _ columns: Int, first: String, rest: String) -> [String] {
        var rows: [String] = [], row = first, isEmpty = true
        for word in text.split(separator: " ").map(String.init) {
            var word = word
            if !isEmpty, row.count + 1 + word.count > columns {
                rows.append(row)
                row = rest
                isEmpty = true
            }
            while row.count + word.count > columns, columns > row.count + 1 {
                let head = String(word.prefix(columns - row.count))
                rows.append(row + head)
                word = String(word.dropFirst(head.count))
                row = rest
            }
            row += (isEmpty ? "" : " ") + word
            isEmpty = false
        }
        return rows + [row]
    }

    static func text(_ agent: BreakerWorld.Agent, columns: Int = 100) -> String {
        let rule = String(repeating: "─", count: columns)
        var lines = ["Claude Code", ""]
        for block in agent.blocks.suffix(6) {
            switch block {
            case let .said(text): lines += wrapped(text, columns, first: "⏺ ", rest: "  ")
            case let .tool(call): lines += ["⏺ \(call)", "  ⎿  ok"]
            }
            lines.append("")
        }
        switch agent.state {
        case .blocked:
            lines += [rule, " Bash command", ""] + agent.question.flatMap { wrapped($0, columns - 3, first: "   ", rest: "   ") } + [""]
            lines += agent.options.enumerated().map { " \($0 == 0 ? "❯" : " ") \($0 + 1). \($1)" } + ["", " Esc to cancel"]
        case .working:
            lines += ["✻ \(agent.spinner)… (48s · ↓ 2k tokens · esc to interrupt)", "", rule, "❯ ", rule, "  ⏵⏵ bypass permissions on"]
        default: lines += [rule, "❯ ", rule, "  ? for shortcuts"]
        }
        return lines.joined(separator: "\n")
    }
}

/// What the runtime would say, and how it changes. Everything goes to the app
/// as the JSON of a real snapshot and through its own reading of it.
struct BreakerWorld {
    enum Block { case said(String), tool(String) }

    struct Agent {
        var pane: Int
        var name: String?
        var state = AgentState.working
        var isGone = false
        /// Gone after it was told more and before it began.
        var endedEarly = false
        /// What it was doing when it went.
        var goneWhile: AgentState?
        var blocks: [Block] = []
        var spinner = "Brewing"
        var question: [String] = []
        var options: [String] = []
        var title: String?
        var completed: Int?
        var cwd: String? = "/tmp"
        /// Done, total, what it does now, and how many minutes ago it said so.
        var progress: (Int, Int, String, Int)?
    }

    /// Everything that can happen, with its data in it, so that a list of these
    /// can be made smaller without changing what is left.
    enum Event {
        case join(String, String), rename(Int, String), ask(Int, [String], [String]), work(Int, String)
        case say(Int, String), tool(Int, String), finish(Int), idle(Int), fail(Int), leave(Int), comeBack(Int), end(Int), child(Int, String)
        case flip(Int), runtimeRestart, reconnecting, live
        case resize(Int, Int), prints(String), draft(String), queue(String), notice(String), masterState(AgentState)
        case progress(Int, Int, Int, String, Int)
        case open(Int), closeAll, history, palette, passed(Int)
    }

    var agents: [Agent] = []
    var journal: [JournalEntry] = []
    var nextPane = 2
    var seq: UInt64 = 0
    var clock = 1_796_000_000.0
    var firstSeen: [String: Date] = [:]

    mutating func note(_ kind: JournalEntry.Kind, _ agent: Agent, _ text: String? = nil, parent: String? = "w1:p1") {
        seq += 1
        clock += 1
        journal.append(JournalEntry(
            seq: seq, atMs: UInt64(clock * 1000), kind: kind, paneID: "w1:p\(agent.pane)",
            parentPaneID: kind == .spawned ? parent : nil, name: agent.name, text: text))
    }

    private mutating func change(_ index: Int, _ body: (inout Agent) -> Void) -> Agent? {
        guard !agents.isEmpty else { return nil }
        let at = index % agents.count
        body(&agents[at])
        return agents[at]
    }

    mutating func join(_ name: String, _ prompt: String, parent: String? = "w1:p1") {
        let agent = Agent(pane: nextPane, name: name.isEmpty ? nil : name)
        nextPane += 1
        agents.append(agent)
        note(.spawned, agent, parent: parent)
        note(.prompted, agent, prompt)
        note(.working, agent)
    }

    mutating func apply(_ event: Event) {
        switch event {
        case let .join(name, prompt): if agents.count < 40 { join(name, prompt) }
        case let .child(index, name):
            if !agents.isEmpty, agents.count < 40 { join(name, "Help", parent: "w1:p\(agents[index % agents.count].pane)") }
        case let .rename(index, name): _ = change(index) { $0.name = name }
        case let .ask(index, question, options):
            if let agent = change(index, { $0.state = .blocked; $0.question = question; $0.options = options; $0.isGone = false; $0.goneWhile = nil; $0.endedEarly = false }) {
                note(.asked, agent)
            }
        case let .work(index, spinner):
            if let agent = change(index, { $0.state = .working; $0.spinner = spinner; $0.completed = nil; $0.isGone = false; $0.goneWhile = nil; $0.endedEarly = false }) {
                note(.working, agent)
            }
        case let .say(index, text): _ = change(index) { $0.blocks.append(.said(text)) }
        case let .tool(index, call): _ = change(index) { $0.blocks.append(.tool(call)) }
        case let .finish(index):
            // Finished is in the journal, so one that is gone is done after that.
            if let agent = change(index, { $0.state = .done; $0.completed = 7; $0.endedEarly = false; $0.goneWhile = $0.isGone ? .done : nil }) { note(.finished, agent) }
        case let .idle(index): _ = change(index) { $0.state = .idle; $0.completed = nil }
        case let .fail(index):
            // What it did by the journal, which is what the app reads: a flip is seen only.
            guard !agents.isEmpty else { return }
            let pane = "w1:p\(agents[index % agents.count].pane)"
            let last = journal.last { $0.paneID == pane && [.working, .asked, .finished].contains($0.kind) }?.kind
            _ = change(index) { if $0.state == .working || $0.state == .blocked { $0.isGone = true; $0.goneWhile = last == .working || last == .asked ? $0.state : .done } }
        // It finished, was told more, and is gone before it began.
        case let .end(index):
            if let agent = change(index, { $0.state = .done; $0.completed = 7 }) { note(.finished, agent); note(.prompted, agent, "And now the docs") }
            _ = change(index) { $0.isGone = true; $0.endedEarly = true }
        case let .comeBack(index): _ = change(index) { $0.isGone = false; $0.endedEarly = false; $0.goneWhile = nil }
        case let .leave(index):
            guard !agents.isEmpty else { return }
            note(.closed, agents[index % agents.count])
            agents.remove(at: index % agents.count)
        case let .progress(index, done, total, now, ago): _ = change(index) { $0.progress = (done, total, now, ago) }
        case let .flip(index): _ = change(index) { $0.state = $0.state == .working ? .idle : .working }
        case .runtimeRestart:
            // Panes come back with their shells, agents are found again later.
            for index in agents.indices { agents[index].state = .unknown }
        default: break
        }
    }

    /// Progress as the runtime tells it, or nothing where the agent never said.
    private func told(_ agent: Agent) -> Any {
        guard let told = agent.progress else { return NSNull() }
        let at = UInt64(max(0, clock - Double(told.3) * 60) * 1000)
        var steps: [[String: Any]] = []
        for index in 0..<max(0, min(told.1, 12)) {
            steps.append(["text": "part \(index)", "state": index < told.0 ? "done" : index == told.0 ? "current" : "open"])
        }
        return ["done": told.0, "total": told.1, "now": told.2, "at_ms": at, "assignments": steps] as [String: Any]
    }

    var snapshotData: Data {
        func value(_ text: String?) -> Any { text ?? NSNull() }
        let panes: [[String: Any]] = [["pane_id": "w1:p1", "terminal_id": "t1", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "idle", "revision": 1, "agent": "claude"]]
            + agents.map {
                [
                    "pane_id": "w1:p\($0.pane)", "terminal_id": "t\($0.pane)", "workspace_id": "w1", "tab_id": "w1:t\($0.pane)",
                    "cwd": value($0.cwd), "agent": NSNull(), "agent_status": $0.isGone ? "unknown" : $0.state.rawValue, "revision": 3,
                ]
            }
        let found: [[String: Any]] = agents.filter { !$0.isGone }.map {
            [
                "pane_id": "w1:p\($0.pane)", "terminal_id": "t\($0.pane)", "workspace_id": "w1", "tab_id": "w1:t\($0.pane)",
                "name": value($0.name), "agent": "claude", "title": value($0.title), "agent_status": $0.state.rawValue,
                "state_change_seq": 4, "completion_seq": $0.completed.map { $0 as Any } ?? NSNull(), "revision": 3, "tokens": ["progress": "3/8"],
                "display_agent": NSNull(),
                "progress": told($0),
            ]
        }
        let snapshot: [String: Any] = [
            "version": "0.9.6", "protocol": 23, "workspaces": [["workspace_id": "w1", "label": NSNull()]],
            "tabs": [["tab_id": "w1:t1", "workspace_id": "w1"]], "panes": panes, "agents": found,
        ]
        return try! JSONSerialization.data(withJSONObject: snapshot)
    }

    /// The app's own rows from the snapshot of now.
    mutating func rows(columns: Int = 100) -> [AgentRow] {
        let snapshot = try! JSONDecoder().decode(SessionSnapshot.self, from: snapshotData)
        let screens = Dictionary(agents.map { ("w1:p\($0.pane)", ClaudeScreen.text($0, columns: columns)) }) { a, _ in a }
        let now = Date(timeIntervalSince1970: clock)
        for agent in agents where firstSeen["w1:p\(agent.pane)"] == nil { firstSeen["w1:p\(agent.pane)"] = now }
        return RowBuilder.rows(
            snapshot: snapshot, journal: journal, screens: screens,
            places: ["/tmp": Place(repo: "vcer", branch: "breaker/with/a/long/branch-name")], firstSeen: firstSeen, now: now)
    }
}

/// One run, whole from its seed.
struct BreakerCase {
    var seed: UInt64
    var width: Int
    var height: Int
    var scale: Double
    var dark: Bool
    var solid: Bool
    var moreContrast: Bool
    var moves: Bool
    var events: [BreakerWorld.Event]

    static let sizes = [
        (900, 600), (900, 480), (960, 640), (1100, 700), (1180, 800), (1280, 720), (1368, 810), (1440, 900), (1512, 982), (1728, 1117),
        (1920, 1080), (2560, 1440), (3440, 1440), (3840, 2160), (5120, 2880),
    ]

    init(seed: UInt64) {
        var r = Seeded(seed)
        self.seed = seed
        (width, height) = r.pick(Self.sizes)
        scale = r.pick([0.85, 1, 1, 1, 1.15, 1.3, 1.6])
        dark = r.chance(0.5)
        solid = r.chance(0.15)
        moreContrast = r.chance(0.1)
        moves = r.chance(0.75)
        events = []
        for _ in 0..<r.pick([0, 1, 2, 5, 8, 10, 10, 14, 25, 40]) { events.append(.join(Sample.name(&r), Sample.prompt(&r))) }
        for _ in 0..<(3 + r.below(6)) { events.append(Self.event(&r)) }
        // After all that was there before, with numbers of its own, so that no
        // seed's earlier part changes.
        var p = Seeded(seed ^ 0x70_726F_6772)
        if p.chance(0.6) {
            for _ in 0..<(1 + p.below(6)) {
                let total = p.pick([0, 1, 3, 8, 8, 12, 40, 200, 1000, 1_000_000_000])
                let done = p.pick([0, total, total / 2, max(total - 1, 0), total + 1, -1])
                events.append(.progress(p.below(40), done, total, p.pick(["", "Reading the config", "n", Sample.said(&p), p.pick(Sample.sentences)]), p.pick([0, 1, 14, 15, 16, 47, 600, 100_000, -60])))
            }
        }
        // One that finished, was told more and is gone before it began (state 'ended'), at
        // any place among the events, sometimes back after that. Numbers of its own too.
        var e = Seeded(seed ^ 0x65_6E64)
        if e.chance(0.3) {
            for _ in 0..<(1 + e.below(2)) {
                let at = e.below(40), place = e.below(events.count + 1)
                events.insert(.end(at), at: place)
                if e.chance(0.3) { events.insert(.comeBack(at), at: place + 1 + e.below(events.count - place)) }
            }
        }
    }

    static func event(_ r: inout Seeded) -> BreakerWorld.Event {
        let at = r.below(40)
        switch r.below(34) {
        case 0, 1: return .join(Sample.name(&r), Sample.prompt(&r))
        case 2: return .rename(at, Sample.name(&r))
        case 3, 4, 5: return .ask(at, Sample.question(&r), Sample.options(&r))
        case 6: return .work(at, r.pick(Sample.spinners))
        case 7, 8, 9, 10: return .say(at, Sample.said(&r))
        case 11: return .tool(at, r.pick(Sample.tools))
        case 12, 13: return .finish(at)
        case 14: return .idle(at)
        case 15: return .fail(at)
        case 16, 17: return .leave(at)
        case 18: return .child(at, Sample.name(&r))
        case 19: return .flip(at)
        case 20: return .runtimeRestart
        case 21: return .reconnecting
        case 22: return .live
        case 23, 24:
            let size = r.pick(sizes)
            return .resize(size.0, size.1)
        case 25, 26: return .prints(Sample.output(&r))
        case 27: return .draft(r.pick(["", "Yes", Sample.said(&r), String(repeating: "line\n", count: 12)]))
        case 28: return .queue(r.pick(["Then run the suite", Sample.said(&r)]))
        case 29: return .notice(Sample.said(&r))
        case 30: return .masterState(r.pick([.idle, .working, .blocked, .done]))
        case 31: return .open(at)
        case 32: return r.pick([.history, .palette])
        default: return .closeAll
        }
    }
}
