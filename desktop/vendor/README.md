# SwiftTerm

Version 1.18.0, commit 7691f85b222a67a66b58499e1b2647443cf0dda7, MIT, from
https://github.com/migueldeicaza/SwiftTerm. Only `Sources/SwiftTerm` is kept.

Patches, in `patches/`, applied to the tree here:

- `cell-background-opacity.patch`: `TerminalView.cellBackgroundOpacity` draws a
  cell's own background translucent in the Metal renderer, for the glass panes.
  Remove it when upstream offers the same.
