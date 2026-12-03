import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore

/// A change on disk becomes hunks of lines for the editor. For every case the hunks,
/// put into the lines of the text before, give exactly the lines of the text after.
final class LineDiffTests: XCTestCase {
    /// Diffs, proves the round trip, and gives the hunks in short: "start-remove+added".
    @discardableResult
    private func check(_ story: Story, _ old: String, _ new: String, _ scenario: String, file: StaticString = #filePath, line: UInt = #line) -> [String] {
        let result = LineDiff.edits(from: old, to: new)
        let before = TextLines(old), after = TextLines(new)
        story.expect(result.base, before.lines.count, "\(scenario): the hunks are made against the \(before.lines.count) lines of the text before", file: file, line: line)
        story.expect(result.lines, after.lines.count, "\(scenario): the count of lines after is \(after.lines.count)", file: file, line: line)
        let applied = before.applying(result.edits)
        story.expect(applied ?? ["the hunks do not fit the text before"], after.lines, "\(scenario): the hunks put into the old lines give the new lines", file: file, line: line)
        var at = -1
        for edit in result.edits {
            story.expect(edit.start > at || (edit.start == at && at == -1), "\(scenario): hunks are in order and do not touch", actual: "\(result.edits)", file: file, line: line)
            story.expect(edit.remove > 0 || !edit.lines.isEmpty, "\(scenario): no hunk is empty", actual: "\(edit)", file: file, line: line)
            at = edit.start + edit.remove
        }
        return result.edits.map { "\($0.start)-\($0.remove)+\($0.lines.count)" }
    }

    func testATextIsItsLinesBetweenLineEnds() {
        let story = Story()
        story.expect(TextLines("").lines, [""], "an empty text has one empty line")
        story.expect(TextLines("a").lines, ["a"], "a text without a line end is one line")
        story.expect(TextLines("a\n").lines, ["a", ""], "a text that ends in a line end has an empty last line")
        story.expect(TextLines("a\nb").lines, ["a", "b"], "two lines, the last without a line end")
        story.expect(TextLines("a\r\nb\r\n").lines, ["a", "b", ""], "a carriage return before a line feed is part of the line end")
        story.expect(TextLines("a\r\nb\r\n").crlf, true, "and the text is known to end its lines so")
        story.expect(TextLines("a\nb\r\nc\n").crlf, false, "with both kinds the one that most lines have counts")
        story.expect(TextLines("\n\n").lines, ["", "", ""], "only line ends are empty lines")
        story.expect(TextLines("a\rb\n").hasLoneReturn, true, "a carriage return inside a line is seen")
        story.expect(TextLines("a\r\nb").hasLoneReturn, false, "one that belongs to a line end is none")
        story.expect(TextLines("héllo\n世界\n🚀").lines, ["héllo", "世界", "🚀"], "lines of any script are kept whole")
        story.expect(TextLines("a\nb\n").text, "a\nb\n", "the lines joined again are the text")
        story.expect(TextLines("a\r\nb\r\n").text, "a\r\nb\r\n", "also with carriage returns")
    }

    func testLinesThatComeAtTheTopInTheMiddleAndAtTheEnd() {
        let story = Story()
        let old = "one\ntwo\nthree\n"
        story.expect(check(story, old, "zero\none\ntwo\nthree\n", "a line at the top"), ["0-0+1"], "one hunk that adds a line before line 1")
        story.expect(check(story, old, "one\ntwo\nmiddle\nthree\n", "a line in the middle"), ["2-0+1"], "one hunk that adds a line before line 3")
        story.expect(check(story, old, "one\ntwo\nthree\nfour\n", "a line at the end"), ["3-0+1"], "one hunk that adds a line before the empty last line")
        story.expect(check(story, old, "one\ntwo\nthree\nfour\nfive\nsix\n", "three lines at the end"), ["3-0+3"], "one hunk of three lines")
        story.expect(check(story, "", "first\n", "into an empty file"), ["0-0+1"], "a line comes before the empty line of an empty file")
        story.expect(check(story, "", "no end", "into an empty file, without a line end"), ["0-1+1"], "the empty line becomes the text")
    }

    func testLinesThatGoOneABlockAndTheWholeFile() {
        let story = Story()
        let old = "one\ntwo\nthree\nfour\nfive\n"
        story.expect(check(story, old, "one\nthree\nfour\nfive\n", "one line goes"), ["1-1+0"], "one hunk that takes line 2")
        story.expect(check(story, old, "one\nfive\n", "a block goes"), ["1-3+0"], "one hunk that takes lines 2 to 4")
        story.expect(check(story, old, "two\nthree\nfour\nfive\n", "the first line goes"), ["0-1+0"], "one hunk at the top")
        story.expect(check(story, old, "one\ntwo\nthree\nfour\n", "the last line goes"), ["4-1+0"], "one hunk before the empty last line")
        story.expect(check(story, old, "", "the whole file goes"), ["0-5+0"], "one hunk that takes every line but the empty last one")
        story.expect(check(story, "only", "", "a file of one line without a line end is emptied"), ["0-1+1"], "its one line becomes the empty line")
    }

    func testLinesThatAreReplaced() {
        let story = Story()
        let old = "one\ntwo\nthree\nfour\nfive\n"
        story.expect(check(story, old, "one\nTWO\nthree\nfour\nfive\n", "one line is replaced"), ["1-1+1"], "one hunk: a line goes and a line comes")
        story.expect(check(story, old, "one\nTWO\nTHREE\nFOUR\nfive\n", "three lines are replaced"), ["1-3+3"], "one hunk of three for three")
        story.expect(check(story, old, "one\nTWO\nthree\nFOUR\nfive\n", "two lines apart are replaced"), ["1-1+1", "3-1+1"], "two hunks with the kept line between them")
        story.expect(check(story, old, "one\nA\nB\nC\nD\nthree\nfour\nfive\n", "one line becomes four"), ["1-1+4"], "one hunk of four for one")
        story.expect(check(story, old, "ONE\ntwo\nthree\nfour\nFIVE\n", "the first and the last line are replaced"), ["0-1+1", "4-1+1"], "one hunk at each end")
    }

    func testOnlyWhiteSpaceChanged() {
        let story = Story()
        story.expect(check(story, "if x {\n  y()\n}\n", "if x {\n    y()\n}\n", "a line is indented more"), ["1-1+1"], "the indented line is replaced")
        story.expect(check(story, "a \nb\n", "a\nb\n", "a space at the end of a line goes"), ["0-1+1"], "that line is replaced")
        story.expect(check(story, "\ta\n", "    a\n", "a tab becomes four spaces"), ["0-1+1"], "that line is replaced")
        story.expect(check(story, "a\n\n\nb\n", "a\n\nb\n", "one of two empty lines goes"), ["2-1+0"], "one empty line is taken")
        story.expect(check(story, "a\nb\n", "a\nb\n", "nothing changed"), [], "no hunk at all")
    }

    func testLineEndsWithAndWithoutCarriageReturns() {
        let story = Story()
        story.expect(check(story, "a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n", "a line changes in a file with carriage returns"), ["1-1+1"], "one line is replaced")
        let result = LineDiff.edits(from: "a\r\nb\r\nc\r\n", to: "a\r\nB\r\nc\r\n")
        story.expect(result.edits.first?.lines ?? [], ["B"], "the line that comes has no carriage return in it, the editor adds the file's own line end")
        story.expect(result.endsChanged, false, "the kind of line end is the same")
        story.when("a whole file goes from line feeds to carriage returns and line feeds")
        let converted = LineDiff.edits(from: "a\nb\n", to: "a\r\nb\r\n")
        story.expect(converted.edits, [], "no line changed, so there is no hunk")
        story.expect(converted.endsChanged, true, "but it is said that the line ends changed")
        story.when("a file has a carriage return inside a line")
        story.expect(LineDiff.edits(from: "a\n", to: "a\rb\n").whole, true, "it is to be given whole, as the editor would break the line there")
        story.expect(check(story, "a\r\nb\n", "a\r\nb\nc\r\n", "a file with both kinds gets a line"), ["2-0+1"], "one line comes")
    }

    func testTheLastLineEndComesAndGoes() {
        let story = Story()
        story.expect(check(story, "a\nb", "a\nb\n", "a file gains its last line end"), ["2-0+1"], "an empty line comes after the last")
        story.expect(check(story, "a\nb\n", "a\nb", "a file loses its last line end").count, 1, "one hunk takes the empty last line")
        story.expect(check(story, "a\nb", "a\nB", "the last line without a line end changes"), ["1-1+1"], "that line is replaced")
        story.expect(check(story, "a", "a\nb", "a second line comes to a file without a line end"), ["1-0+1"], "one line comes after the first")
        story.expect(check(story, "a\nb", "a", "the second line goes and no line end is left").count, 1, "one hunk takes the second line")
    }

    func testEveryScriptAndSign() {
        let story = Story()
        let old = "plain\n😀 emoji 👨‍👩‍👧‍👦 family\ne\u{301} combining\n漢字 と かな\nعربى ועברית right to left\n\ttab\tseparated\n"
        check(story, old, old.replacingOccurrences(of: "😀", with: "😎"), "an emoji is replaced by another")
        check(story, old, old.replacingOccurrences(of: "e\u{301}", with: "é"), "a letter with a combining mark becomes the one sign for it")
        check(story, old, old.replacingOccurrences(of: "漢字", with: "漢字漢字"), "a line of CJK grows")
        check(story, old, old.replacingOccurrences(of: "عربى", with: "عربية"), "a right to left line changes")
        check(story, old, old.replacingOccurrences(of: "\ttab", with: "    tab"), "a tab becomes spaces")
        let result = LineDiff.edits(from: old, to: old.replacingOccurrences(of: "👨‍👩‍👧‍👦", with: "👨‍👩‍👧"))
        story.expect(result.edits.count, 1, "a family of four that becomes a family of three is one changed line")
        story.expect(result.edits.first?.lines ?? [], ["😀 emoji 👨‍👩‍👧 family"], "and the new line is whole, no sign is cut")
        story.expect(LineDiff.edits(from: "e\u{301}\n", to: "é\n").edits.count, 1, "two ways to write the same letter are a change, as they are different bytes on disk")
    }

    func testTwoChangesThatComeInOneBatch() {
        let story = Story()
        let first = "a\nb\nc\nd\ne\nf\n"
        let second = "a\nB\nc\nd\ne\nf\n", third = "a\nB\nc\nd\ne\nF\ng\n"
        story.given("a file that two writes change before it is read once: first line 2, then lines 6 and 7")
        story.expect(check(story, first, third, "both writes at once"), ["1-1+1", "5-1+2"], "the diff of before and after has both changes, each in its own hunk")
        story.when("they are taken one after the other instead")
        let one = TextLines(first).applying(LineDiff.edits(from: first, to: second).edits) ?? []
        let two = TextLines(lines: one).applying(LineDiff.edits(from: second, to: third).edits) ?? []
        story.expect(two, TextLines(third).lines, "the result is the same text")
    }

    func testAFileOfFiftyThousandLinesIsDiffedInUnderThirtyMilliseconds() {
        let story = Story()
        var lines = (0..<50_000).map { "    func method\($0)(value: Int) -> Int { return value * \($0) + offset } // line \($0 + 1)" }
        let old = lines.joined(separator: "\n") + "\n"
        story.given("a file of 50,000 lines, \(old.utf8.count / 1024) KB")
        var cases: [(String, String)] = []
        lines[25_000] = "    // changed"
        cases.append(("one line changed in the middle", lines.joined(separator: "\n") + "\n"))
        lines.insert(contentsOf: (0..<40).map { "    let added\($0) = \($0)" }, at: 100)
        lines.removeSubrange(40_000..<40_020)
        cases.append(("40 lines added near the top, 20 taken near the end, one changed in the middle", lines.joined(separator: "\n") + "\n"))
        for index in stride(from: 500, to: 49_000, by: 500) { lines[index] += " // touched" }
        cases.append(("and 97 more lines changed all over the file", lines.joined(separator: "\n") + "\n"))
        for (name, new) in cases {
            var times: [Double] = []
            var hunks = 0
            for _ in 0..<5 {
                let began = Date()
                let result = LineDiff.edits(from: old, to: new)
                times.append(Date().timeIntervalSince(began) * 1000)
                hunks = result.edits.count
            }
            let worst = times.max() ?? 0
            story.note("\(name): \(hunks) hunks, \(times.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms")
            Budgets.record("diff 50,000 lines, \(name), worst of 5 (ms)", worst, budget: 30)
            story.expect(worst < 30, "\(name): the diff takes under 30 ms, the worst of 5", actual: "\(worst) ms")
            check(story, old, new, name)
        }
    }

    func testAFileThatIsWrittenAnewFromTopToBottomStillGivesHunksThatFit() {
        let story = Story()
        let old = (0..<6_000).map { "old line \($0)" }.joined(separator: "\n") + "\n"
        let new = (0..<7_000).map { "new line \($0)" }.joined(separator: "\n") + "\n"
        story.given("6,000 lines that become 7,000 lines with nothing in common")
        let began = Date()
        let result = LineDiff.edits(from: old, to: new)
        let ms = Date().timeIntervalSince(began) * 1000
        story.note("it took \(String(format: "%.1f", ms)) ms and gave \(result.edits.count) hunk")
        story.expect(result.edits.count, 1, "the search gives up early and the change is one hunk over everything")
        story.expect(ms < 400, "and it does not take long to give up", actual: "\(ms) ms")
        story.expect(TextLines(old).applying(result.edits) ?? [], TextLines(new).lines, "the one hunk gives the new lines")
    }

    func testTenThousandPairsOfTextsAtRandomAllComeOutRight() {
        let story = Story()
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ below: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(max(below, 1)))
        }
        let words = ["", "a", "b", "let x = 1", "}", "{", "  indented", "é", "🚀", "same", "same", "\t", "x x x"]
        func text() -> String {
            let count = next(14)
            var out = ""
            for index in 0..<count {
                out += words[next(words.count)]
                if index < count - 1 || next(3) > 0 { out += next(8) == 0 ? "\r\n" : "\n" }
            }
            return out
        }
        story.given("10,000 pairs of texts made at random from a few lines, some alike, with both kinds of line end, with and without a last line end")
        var failures: [String] = []
        for round in 0..<10_000 {
            let old = text()
            // Half of the pairs are a text and a few changes to it, as an edit is.
            var new = text()
            if round % 2 == 0 {
                var lines = TextLines(old).lines
                for _ in 0..<(1 + next(3)) {
                    let at = next(lines.count + 1)
                    switch next(3) {
                    case 0: lines.insert(words[next(words.count)], at: at)
                    case 1: if at < lines.count { lines.remove(at: at) }
                    default: if at < lines.count { lines[at] = words[next(words.count)] }
                    }
                }
                new = lines.joined(separator: "\n")
            }
            let result = LineDiff.edits(from: old, to: new)
            let before = TextLines(old), after = TextLines(new)
            if before.hasLoneReturn || after.hasLoneReturn { continue }
            if before.applying(result.edits) != after.lines || result.base != before.lines.count || result.lines != after.lines.count {
                failures.append("pair \(round): \(old.debugDescription) to \(new.debugDescription) gave \(result.edits)")
                if failures.count >= 5 { break }
            }
        }
        story.expect(failures, [], "for every pair the hunks put into the old lines give the new lines, and the counts of lines are right")
    }

    func testTheLastLineAHunkTouchedIsWhereTheFlagGoes() {
        let story = Story()
        story.expect(LineDiff.edits(from: "a\nb\nc\n", to: "a\nb\nc\n").lastLine, nil, "with no change there is no place")
        story.expect(LineDiff.edits(from: "a\nb\nc\n", to: "a\nX\nY\nc\n").lastLine, 3, "after two lines came for line 2, the last of them is line 3")
        story.expect(LineDiff.edits(from: "a\nb\nc\n", to: "a\nc\n").lastLine, 2, "where a line went, it is the line that stands there now")
        story.expect(LineDiff.edits(from: "a\nb\nc\nd\n", to: "A\nb\nc\nD\nE\n").lastLine, 5, "with two hunks it is the last line of the last one")
    }
}
