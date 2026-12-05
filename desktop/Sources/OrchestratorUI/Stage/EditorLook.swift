import AppKit
import OrchestratorCore

/// The editor's look, made from the tokens. Monaco gets a color for every name it
/// knows, so none of its own defaults is left, and the page gets the same motion
/// scale and curve as the app.
enum EditorLook {
    static func hex(_ rgb: UInt32, _ share: UInt32 = Stage.Share.whole) -> String { Stage.hex(rgb, share) }

    /// Nothing at all, in the ground's own tone.
    static func none(_ ink: Stage.Ink) -> String { hex(ink.ground, 0) }

    static func theme(dark: Bool, reduced: Bool, ids: [String], scale: CGFloat = 1) -> EditorTheme {
        let ink = Stage.ink(dark: dark)
        var colors = named(ink)
        for id in ids where colors[id] == nil { colors[id] = fallback(id, ink) }
        return EditorTheme(
            dark: dark, colors: colors, rules: rules(ink),
            marks: [
                "wash": hex(ink.accent, Stage.Share.wash), "gone": hex(ink.bad, Stage.Share.gone), "marker": hex(ink.accent),
                "flag": hex(ink.accent), "flag-text": hex(ink.ground), "ground": hex(ink.ground), "muted": hex(ink.muted),
                "rule": hex(ink.text, Stage.Share.line), "removed": hex(ink.bad), "added": hex(ink.ok),
                // His own text beside an agent's, in a comparison.
                "mine": hex(ink.function), "mine-line": hex(ink.function, Stage.Share.quiet), "mine-text": hex(ink.function, Stage.Share.wash),
                "theirs-text": hex(ink.accent, Stage.Share.selection),
            ],
            motion: [
                "quick": Stage.Motion.quick * 1000, "panel": Stage.Motion.panel * 1000, "hunk": Stage.Motion.hunk * 1000,
                "wash": Stage.Motion.wash * 1000, "hold": Stage.Motion.hold * 1000, "autosave": Stage.Motion.autosave * 1000,
                "rest": Stage.Motion.rest * 1000,
            ],
            ease: Stage.Motion.curve, reduced: reduced,
            fontFamily: Stage.codeFamily, fontSize: Double((Stage.codeSize * scale).rounded()), lineHeight: Double((Stage.codeLine * scale).rounded()))
    }

    /// What is seen most, each by its role.
    static func named(_ ink: Stage.Ink) -> [String: String] {
        let clear = none(ink)
        let line = hex(ink.text, Stage.Share.line)
        return [
            "foreground": hex(ink.text),
            "focusBorder": clear,
            "editor.background": hex(ink.ground),
            "editor.foreground": hex(ink.text),
            "editorGutter.background": hex(ink.ground),
            "editorLineNumber.foreground": hex(ink.text, Stage.Share.faint),
            "editorLineNumber.activeForeground": hex(ink.text),
            "editorCursor.foreground": hex(ink.accent),
            "editorCursor.background": hex(ink.ground),
            "editor.selectionBackground": hex(ink.accent, Stage.Share.selection),
            "editor.inactiveSelectionBackground": hex(ink.accent, Stage.Share.quiet),
            "editor.selectionHighlightBackground": hex(ink.accent, Stage.Share.quiet),
            "editor.wordHighlightBackground": hex(ink.accent, Stage.Share.quiet),
            "editor.wordHighlightStrongBackground": hex(ink.accent, Stage.Share.quiet),
            "editor.lineHighlightBackground": hex(ink.text, Stage.Share.hover),
            "editor.lineHighlightBorder": clear,
            "editor.rangeHighlightBackground": hex(ink.accent, Stage.Share.hover),
            "editor.findMatchBackground": hex(ink.gold, Stage.Share.match),
            "editor.findMatchHighlightBackground": hex(ink.gold, Stage.Share.quiet),
            "editor.findRangeHighlightBackground": hex(ink.text, Stage.Share.hover),
            "editorBracketMatch.background": hex(ink.accent, Stage.Share.quiet),
            "editorBracketMatch.border": clear,
            "editorIndentGuide.background1": hex(ink.text, Stage.Share.hover),
            "editorIndentGuide.activeBackground1": line,
            "editorWhitespace.foreground": hex(ink.text, Stage.Share.quiet),
            "editorWidget.background": hex(ink.chrome),
            "editorWidget.foreground": hex(ink.text),
            "editorWidget.border": line,
            "editorHoverWidget.background": hex(ink.chrome),
            "editorHoverWidget.border": line,
            "editorSuggestWidget.background": hex(ink.chrome),
            "editorSuggestWidget.border": line,
            "editorSuggestWidget.selectedBackground": hex(ink.accent, Stage.Share.selection),
            "editorSuggestWidget.highlightForeground": hex(ink.accent),
            "editorOverviewRuler.border": clear,
            "editorOverviewRuler.background": clear,
            "editorError.foreground": hex(ink.bad),
            "editorWarning.foreground": hex(ink.gold),
            "editorInfo.foreground": hex(ink.accent),
            "editorHint.foreground": hex(ink.muted),
            "editorLink.activeForeground": hex(ink.accent),
            "scrollbar.shadow": clear,
            "scrollbarSlider.background": hex(ink.text, Stage.Share.quiet),
            "scrollbarSlider.hoverBackground": hex(ink.text, Stage.Share.line),
            "scrollbarSlider.activeBackground": hex(ink.text, Stage.Share.selection),
            "widget.shadow": clear,
            "widget.border": line,
            "input.background": hex(ink.ground),
            "input.foreground": hex(ink.text),
            "input.border": line,
            "inputOption.activeBackground": hex(ink.accent, Stage.Share.selection),
            "inputOption.activeBorder": clear,
            "inputOption.activeForeground": hex(ink.text),
            "button.background": hex(ink.accent),
            "button.foreground": hex(ink.ground),
            "button.hoverBackground": hex(ink.accent),
            "badge.background": hex(ink.accent),
            "badge.foreground": hex(ink.ground),
            "list.activeSelectionBackground": hex(ink.accent, Stage.Share.selection),
            "list.activeSelectionForeground": hex(ink.text),
            "list.inactiveSelectionBackground": hex(ink.accent, Stage.Share.quiet),
            "list.focusBackground": hex(ink.accent, Stage.Share.selection),
            "list.hoverBackground": hex(ink.text, Stage.Share.hover),
            "list.highlightForeground": hex(ink.accent),
            "diffEditor.insertedTextBackground": hex(ink.ok, Stage.Share.wash),
            "diffEditor.removedTextBackground": hex(ink.bad, Stage.Share.wash),
            "diffEditor.insertedLineBackground": hex(ink.ok, Stage.Share.quiet),
            "diffEditor.removedLineBackground": hex(ink.bad, Stage.Share.quiet),
            "diffEditor.border": line,
            "diffEditor.diagonalFill": hex(ink.text, Stage.Share.hover),
            "diffEditorGutter.insertedLineBackground": hex(ink.ok, Stage.Share.quiet),
            "diffEditorGutter.removedLineBackground": hex(ink.bad, Stage.Share.quiet),
            "minimap.background": hex(ink.ground),
            "editorStickyScroll.background": hex(ink.ground),
            "peekViewEditor.background": hex(ink.ground),
            "peekViewResult.background": hex(ink.chrome),
            "peekViewTitle.background": hex(ink.chrome),
            "menu.background": hex(ink.chrome),
            "menu.foreground": hex(ink.text),
            "menu.selectionBackground": hex(ink.accent, Stage.Share.selection),
            "menu.selectionForeground": hex(ink.text),
            "quickInput.background": hex(ink.chrome),
            "quickInput.foreground": hex(ink.text),
            "dropdown.background": hex(ink.chrome),
            "dropdown.foreground": hex(ink.text),
            "dropdown.border": line,
            "textLink.foreground": hex(ink.accent),
            "textLink.activeForeground": hex(ink.accent),
            "errorForeground": hex(ink.bad),
            "descriptionForeground": hex(ink.muted),
            "disabledForeground": hex(ink.text, Stage.Share.faint),
            "icon.foreground": hex(ink.muted),
        ]
    }

    /// A color for any other name, from what the name says it is for.
    static func fallback(_ id: String, _ ink: Stage.Ink) -> String {
        let name = id.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        let surface = has("widget", "menu", "quickinput", "dropdown", "peekview", "notification", "banner", "toolbar", "statusbar", "panel", "sidebar", "chat", "keybindinglabel", "actionlist")
        let tone: UInt32? = has("error", "removed", "deleted", "invalid") ? ink.bad
            : has("warning", "modified", "conflict") ? ink.gold
            : has("inserted", "added") ? ink.ok
            : has("info", "link") ? ink.accent : nil
        if has("shadow") { return none(ink) }
        if has("border", "outline", "separator", "ruler", "guide", "stroke") {
            return tone.map { hex($0, Stage.Share.match) } ?? hex(ink.text, Stage.Share.line)
        }
        if has("foreground", "color") && !has("background") {
            if let tone { return hex(tone) }
            if has("highlight", "match", "focus", "active") && !has("inactive") { return hex(ink.accent) }
            if has("inactive", "disabled", "placeholder", "description", "ghost", "hint", "unnecessary", "linenumber", "whitespace", "icon") { return hex(ink.muted) }
            return hex(ink.text)
        }
        if has("background") || has("fill") {
            if let tone { return hex(tone, Stage.Share.quiet) }
            if has("selection") && !has("inactive") { return hex(ink.accent, Stage.Share.selection) }
            if has("highlight", "match", "focus", "active", "selection") { return hex(ink.accent, Stage.Share.quiet) }
            if has("hover") && !surface { return hex(ink.text, Stage.Share.hover) }
            if has("button", "badge", "progressbar", "checkbox", "radio") { return has("secondary") ? hex(ink.text, Stage.Share.quiet) : hex(ink.accent) }
            if has("slider", "thumb") { return hex(ink.text, Stage.Share.quiet) }
            if surface || has("input") { return hex(ink.chrome) }
            if has("gutter", "minimap", "editor.", "stickyscroll") && !has("line", "range", "word", "text", "symbol", "bracket") { return hex(ink.ground) }
            return none(ink)
        }
        if let tone { return hex(tone) }
        return hex(ink.muted)
    }

    /// The inks of code. Calm: six of them, and the comment leans.
    static func rules(_ ink: Stage.Ink) -> [[String: String]] {
        func rule(_ token: String, _ color: UInt32, _ style: String? = nil) -> [String: String] {
            var out = ["token": token, "foreground": String(format: "%06X", color)]
            if let style { out["fontStyle"] = style }
            return out
        }
        return [
            rule("", ink.text), rule("invalid", ink.bad), rule("emphasis", ink.text, "italic"), rule("strong", ink.text, "bold"),
            rule("comment", ink.comment, "italic"), rule("keyword", ink.keyword), rule("keyword.json", ink.keyword),
            rule("operator", ink.text), rule("delimiter", ink.muted), rule("delimiter.html", ink.muted), rule("delimiter.xml", ink.muted),
            rule("string", ink.string), rule("string.key.json", ink.function), rule("string.value.json", ink.string),
            rule("string.escape", ink.number), rule("regexp", ink.string), rule("number", ink.number), rule("number.hex", ink.number),
            rule("constant", ink.number), rule("type", ink.type), rule("type.identifier", ink.type), rule("namespace", ink.type),
            rule("identifier", ink.text), rule("variable", ink.text), rule("variable.predefined", ink.function),
            rule("function", ink.function), rule("annotation", ink.function), rule("attribute.name", ink.function),
            rule("attribute.value", ink.string), rule("tag", ink.tag), rule("metatag", ink.tag), rule("key", ink.function),
            rule("meta", ink.muted), rule("predefined", ink.function),
        ]
    }
}
