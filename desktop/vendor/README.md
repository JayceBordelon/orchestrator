# SwiftTerm

Version 1.18.0, commit 7691f85b222a67a66b58499e1b2647443cf0dda7, MIT, from
https://github.com/migueldeicaza/SwiftTerm. Only `Sources/SwiftTerm` is kept.

Patches, in `patches/`, applied to the tree here:

- `cell-background-opacity.patch`: `TerminalView.cellBackgroundOpacity` draws a
  cell's own background translucent in the Metal renderer, for the glass panes.
  Remove it when upstream offers the same.
- `dim-and-curl.patch`: dim text keeps 70 percent of its ink, so it stays
  readable on glass, and the Metal wave underline is drawn pixel by pixel.
- `powerline-thin.patch`: the two thin powerline separators (E0B1, E0B3) are
  drawn like the filled ones instead of as a missing glyph.
- `host-rows.patch`: rows the host draws itself (`hiddenRows`), the ink of a plain
  mark at the start of a row (`headInk`), and the size of a cell.

# monaco-editor

Version 0.52.2, MIT, from https://github.com/microsoft/monaco-editor, the npm package
`monaco-editor@0.52.2` (sha256 of the tarball
c280cdcf0b0c13d1a2bf01af958d4387ed06d7f6c918401d00c4adcae1bc72b6). Only `min/vs` is kept,
without the `nls.messages.*.js` translations, with `LICENSE` and `ThirdPartyNotices.txt`.
No patches. `scripts/bundle` copies it into the app's Resources, and the app serves it to
its one editor page itself (`EditorFiles`). Nothing is loaded from a network.
