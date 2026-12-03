import Foundation
import OrchestratorCore
import SwiftUI

/// The orchestrator writes Markdown. A reply is drawn as a page: paragraphs,
/// lists, headings and quoted code. Only quoted code is monospaced.
enum Markdown {
    enum Block: Equatable {
        case paragraph(String)
        case heading(String)
        case item(marker: String, text: String, depth: Int)
        case code(String)
        case quote(String)
        case rule
    }

    /// Parsed once per text: a reply is drawn again on every change of the window,
    /// and parsing it each time made scrolling and typing lag.
    private final class Boxed<T>: NSObject { let value: T; init(_ value: T) { self.value = value } }
    private nonisolated(unsafe) static let blockCache: NSCache<NSString, Boxed<[Block]>> = { let c = NSCache<NSString, Boxed<[Block]>>(); c.countLimit = 600; return c }()
    private nonisolated(unsafe) static let inlineCache: NSCache<NSString, Boxed<AttributedString>> = { let c = NSCache<NSString, Boxed<AttributedString>>(); c.countLimit = 4000; return c }()

    static func blocks(_ text: String) -> [Block] {
        if let kept = blockCache.object(forKey: text as NSString) { return kept.value }
        let made = parse(text)
        blockCache.setObject(Boxed(made), forKey: text as NSString)
        return made
    }

    private static func parse(_ text: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let open = code {
                    out.append(.code(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(raw)
                continue
            }
            if line.isEmpty {
                flush()
                continue
            }
            // A table is shown as it was written, in its columns.
            if line.hasPrefix("|") {
                flush()
                if case let .code(before)? = out.last, before.hasPrefix("|") {
                    out[out.count - 1] = .code(before + "\n" + line)
                } else {
                    out.append(.code(line))
                }
                continue
            }
            if line.allSatisfy({ "-*_".contains($0) }), line.count >= 3 {
                flush()
                out.append(.rule)
                continue
            }
            if line.hasPrefix("#") {
                flush()
                out.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.hasPrefix("> ") {
                flush()
                out.append(.quote(String(line.dropFirst(2))))
                continue
            }
            let depth = (raw.prefix { $0 == " " }.count) / 2
            if let marker = ["- ", "* ", "+ "].first(where: line.hasPrefix) {
                flush()
                _ = marker
                out.append(.item(marker: "•", text: String(line.dropFirst(2)), depth: depth))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].count <= 3, line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
                line[line.index(after: dot)...].hasPrefix(" ")
            {
                flush()
                out.append(.item(marker: String(line[...dot]), text: String(line[line.index(dot, offsetBy: 2)...]), depth: depth))
                continue
            }
            paragraph.append(line)
        }
        if let open = code { out.append(.code(open.joined(separator: "\n"))) }
        flush()
        return out
    }

    /// Bold, italics, code spans and links in a line.
    static func inline(_ text: String) -> AttributedString {
        if let kept = inlineCache.object(forKey: text as NSString) { return kept.value }
        let made = parseInline(text)
        inlineCache.setObject(Boxed(made), forKey: text as NSString)
        return made
    }

    private static func parseInline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var found = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in found.runs where run.inlinePresentationIntent?.contains(.code) == true {
            found[run.range].font = Crew.font(13.5, 1, mono: true)
            found[run.range].backgroundColor = Theme.text.opacity(0.07)
        }
        return found
    }
}

/// A reply of the orchestrator, as a page.
struct MarkdownText: View, Equatable {
    let text: String
    var color = Theme.text

    static func == (a: MarkdownText, b: MarkdownText) -> Bool { a.text == b.text && a.color == b.color }
    @Environment(\.textScale) private var scale

    var body: some View {
        let blocks = Markdown.blocks(text)
        VStack(alignment: .leading, spacing: 10 * scale) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(_ block: Markdown.Block) -> some View {
        switch block {
        case let .paragraph(text):
            SwiftUI.Text(Markdown.inline(text)).font(Crew.body(scale)).foregroundStyle(color).lineSpacing(4 * scale)
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(text):
            SwiftUI.Text(Markdown.inline(text)).font(Crew.font(15, scale, .semibold)).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        case let .item(marker, text, depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SwiftUI.Text(marker).font(Crew.body(scale)).foregroundStyle(Theme.muted)
                    .frame(minWidth: 12, alignment: .trailing)
                SwiftUI.Text(Markdown.inline(text)).font(Crew.body(scale)).foregroundStyle(color).lineSpacing(4 * scale)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 18)
        case let .code(text):
            ScrollView(.horizontal, showsIndicators: false) {
                SwiftUI.Text(text).font(Crew.font(13, scale, mono: true)).foregroundStyle(color)
                    .fixedSize()
                    .padding(12)
            }
            .background(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous).fill(Theme.text.opacity(0.05)))
        case let .quote(text):
            SwiftUI.Text(Markdown.inline(text)).font(Crew.body(scale)).foregroundStyle(Theme.muted)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 2) }
                .fixedSize(horizontal: false, vertical: true)
        case .rule:
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}
