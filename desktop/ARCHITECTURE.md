# The macOS app

A Swift package with three parts. `OrchestratorCore` knows the runtime and no view.
`OrchestratorUI` is everything that is seen. `OrchestratorDesktop` is `main.swift`.
It has no dependency on the network. SwiftTerm is under `vendor/`.

## What holds everywhere

- The person types in one place, the message bar, and it goes to the orchestrator.
  An agent takes no keys. The exceptions are in the Emergency menu, off at each start.
- Nothing is sent without a key or a click of the person, and nothing by itself after a
  start. A message whose fate is not known goes back to the bar and is never sent twice.
- What an agent prints is untrusted. It goes through `Text.clean` before it is drawn, and
  through `Masked` where it is kept, copied or shown larger.
- A state is said only when the runtime says it. A number that is not known is not shown.
- Text wraps and is never cut. All design values are tokens in `Tokens.swift`.
- A runtime is never ended by the app, and never started over one that has the socket.

## From the runtime to the screen

`ApiClient` asks over the JSON socket, one request for each connection. `EventStream`
says when to ask again. `SessionStore` puts the snapshot, the screens of agents and the
journal together into `rows`, and says in `phase` where the app stands with its server.
`TerminalStream` speaks the binary protocol of the client socket for each terminal that
is seen, and `TerminalHost` gives its bytes to the terminal view.

`AppModel` holds what is open and what was said. `Messages` is the queue, kept in a file
only the person can read. `Traffic` turns new journal entries into light.

## The stage

`WindowLayout` is a pure function from the window's size, the cards and the bar to the
places of everything at rest. `Stage` is where they are now. `RowMotion` moves them, with
one critically damped spring for each place and width and one for the row. `StageView`
hosts them in AppKit, so that a frame of motion lays out no text.

A card is a `CardHost` with two hosting views. SwiftUI makes a drawing view for each line
of text, and AppKit keeps a dependency on it for ever, so a host is made anew behind the
one in sight after 120 changes. `GrowthTests` measures that.

`Lines` breaks text to whole words and remembers what it laid out. The key holds everything
that the result depends on.

## Light

`WorldView` draws the ground and the panes of glass, `StrandView` draws the strands, the
pulses and the light around who works. Each is one Metal layer that rests when nothing
changes. Both renderers also draw into a texture, and the tests look at those pictures.

## The server behind it

`ServerLauncher` starts the runtime inside the app, with the environment of a login shell.
`UnixSocket.holder` asks the kernel who has a socket, because a busy listener refuses a
connection as a dead one does. Its third answer is `unknown`, which is never taken for
nobody. A runtime of the old name is only watched: its terminals are observed and get
nothing. `AppSocket` takes one request, to show a page, and only from the orchestrator's
own pane as the kernel names the caller.

## Settings

`ClaudeHome`, `Transcript` and `JSONText` read what Claude Code keeps. A write goes through
`SafeFile`: over exactly what was read, with a backup and an undo, or not at all.

## Tests

Run everything through `scripts/clean-env`. It takes the runtime of the person out of reach
and proves that before it runs anything. `MockupGateTests` compares places and pictures with
the design. The `Breaker` tests draw seeds, scenes and every cell of size, text and setting,
read the text from the pixels, and check rules. `PlantedTests` and `BreakerPlantTests` put
faults in and prove that each rule sees its own.

A picture drawn by a test is no window. What only a window can show is in the script that
`scripts/captures` runs when the person says so.
