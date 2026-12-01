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
