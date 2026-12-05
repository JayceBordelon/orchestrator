# The macOS app

A Swift package with three parts. `OrchestratorCore` knows the runtime and no view.
`OrchestratorUI` is everything that is seen. `OrchestratorDesktop` is `main.swift`.
It has no dependency on the network. SwiftTerm and Monaco are under `vendor/`.

## What holds everywhere

- The person types in one place, the entry box, and it goes to the orchestrator.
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

## The window

`CrewView` is a conversation with the orchestrator and its crew beside it. The master's
terminal is never shown: its host stays connected out of sight, so a key of the person
still reaches its own questions.

`ConversationFeed` follows the master's transcript (`SessionStore.masterTranscript`) with
`ConversationTail`, which reads each byte once, off the main thread. `Conversation` keeps
what the person said, the master's replies, what agents reported (by the journal's sending
pane) and one folded step of work. Tools, thinking and the program's own lines are never a
message. `ConversationView` draws it in a column of at most 720 points, with question cards
and the entry box under it, the only input. An agent's card answer goes to the master as a
message, which passes it on with the runtime's answer API. It is queued once, and not sent
when its question ended while it waited. A clock in a question ("in 1:56") does not make it
another question, so the card keeps its answer while the clock counts down. The orchestrator's own question takes
keys on its hidden terminal: a digit for a numbered menu, the arrows and Return for one
without numbers (`Question.numbered`, `Question.keys(for:)`), since Claude Code ignores a
digit there. "Answer sent" is checked 4 seconds later and the card comes back if the same
question still stands. Its card also has Dismiss (Escape). A queued message says why it
waits, once, under the last one.

Files, pictures and videos dropped on the conversation or the entry box go into the
message by their path. Promised files (Photos, a screenshot's thumbnail) are copied into
`pictures/` beside the runtime first. While the orchestrator works, the working line shows
Claude Code's own turning word (`Activity.live`, as "Gestating…") with a turning glyph,
and so does the card of each working agent (`AgentRow.live`).

The orchestrator's reply shows as it is written. Its pane runs `orchestrator master`
(`src/stream_master/`), which hosts Claude Code in print mode with stream-json and keeps
every line of the stream in `master-live.jsonl` beside the runtime's socket. `LiveTail`
follows that file with a file watch off the main thread and `LiveReply` builds each text
block of the reply, known by its message id and its text (the transcript writes thinking
and text as lines of their own, so an index within the message is no key).
`LiveFeed` tells the view at most every 33 ms, and `LiveBlocksView` draws each block in a
hosting view of its own (`LiveText`), so the AppKit records of a changing text go with it.
When the transcript has the block, the finished reply takes its place with the same text,
the same size and the same place, and a reply cut off by Escape goes with its turn. A live
block's view id is never the finished reply's: text after a tool result is block 0 in both,
and two views with one id in a lazy stack keep an old drawing (`LiveSwapTests`). The
transcript stays the record. The host's screen speaks Claude Code's shapes, so states,
the turning word and question cards come from the terminal as before.

Skills and slash commands. The stream host keeps what Claude Code says the session
offers (its `initialize` answer, `commands_changed` and each `init`) and writes it to
`master-commands.json` beside the live file, which it removes when it ends
(`src/stream_master/commands.rs`). Typing `/` at the start of the entry box opens
`SlashMenuView` over it: name, argument hint, description and source, ranked by
`SlashCommands.rank` (recently used first, kept in the app's defaults). Arrows, Ctrl N
and Ctrl P, Tab, Return, the mouse and Escape work as in Claude Code, and after
"/name " the field draws the argument hint. Without a host (Claude Code in a terminal)
`SkillFolders` reads the person's, the project's and the plugins' skill folders. A
command goes as the line typed, so the queue and Send now hold for it, and Claude Code
runs it. The transcript's `<command-name>` lines become one `.command` message
(`CommandRunView`), with what a built in command printed under it.

It should feel as quick as a chat with one model, with its own look: what you send
shows at once (`AppModel.echoes`, until the transcript has it), and nothing waits on a
poll that an event can say sooner.

Performance rules. A `@Published` value makes every view that watches its object draw
again on every set, even to the value it had, so `SessionStore` sets only what changed
(a quiet refresh must publish nothing). Message views are `Equatable` and take plain
values, never the store, so a store change does not redraw the conversation. Markdown
is parsed once per text (`Markdown` caches blocks and inline runs).

The AppKit leak to know (the growth test, `scripts/growth-test`, rule in
kept/desktop/growth/RULE.md). Each time SwiftUI puts a new AppKit view into a parent
(`addSubview`), AppKit leaves an `NSKeyValueDependency` record in that parent that is
freed only with the parent. SwiftUI puts in a new drawing view for every text whose
content changed, and for every view that an `if` puts in or takes out. So:

- Nothing animates by changing text. The turning glyph is fixed layers that are faded,
  turned and scaled, and a live clock shows whole minutes (`Clock.live`).
- A view that changes with state is one set of views whose opacity changes
  (`StateDot`), and a timer is a paused `TimelineView`, never one an `if` adds.
- What changes often lives in a scroll view that is made anew after so many changes
  while nobody touches it (`AgentList.renewAfter`). The window's root hosting view is
  never made anew, so nothing that changes often may draw straight into it.

Measured on Dec 2: +560 records a minute with ten agents before, flat after.

Unseen (`AppModel.isSeen`, from the window's occlusion), the store reads no screens of
working agents and no models, the transcript is read every 15 s, and the glyph rests.
A model is read again at most every 30 s, a transcript that is not found is searched
for again after 30 s, and a runtime that stays away is asked about every 5 s.

`AgentList` has a row for each agent: its state, its model (`ModelName`, from the end of its
transcript), one plain sentence (`Gist`, never a path, hash or version) and an n/m bar.
Under 900 points it is a row of chips. `AgentPage` takes the conversation's place for one
agent, with its terminal behind a disclosure. With nothing said and no agents only the
entry box is there.

`WorldView` draws the glass behind Settings and rests when nothing changes.

## The server behind it

`ServerLauncher` starts the runtime inside the app, with the environment of a login shell.
`UnixSocket.holder` asks the kernel who has a socket, because a busy listener refuses a
connection as a dead one does. Its third answer is `unknown`, which is never taken for
nobody. A runtime of the old name is only watched: its terminals are observed and get
nothing. `AppSocket` takes two requests. `ui.show` shows a page, and only for an
orchestrator's own pane as the kernel names the caller. `project.open` is still taken from
any process of the same user (`getpeereid`), and answered with a refusal that says what
opens a window: no window on a folder is opened by hand (see the next part).

## The stage: one window per agent, on its directory

The app has one window of its own, the conversation with the orchestrator (`CrewView`).
Every other window is an agent's (`AgentWindows`, one `AgentSite` per agent): the files of
the directory that agent works in, in an editor, with the tree on one side and its panes
(Preview, Tests, Progress) on the other. Nobody opens a window on a folder by hand: Open
Folder, Open Recent, a folder dropped on the Dock icon and `orchestrator open` open none.

- A window opens with the agent's first reported write inside its directory, or when the
  agent asks (`orchestrator ide open [--dir]`, the journal's kind `ide`, also sent by
  `task open --ide`). `AgentPlace` says which directory: the checkout the agent stands in
  (a clone or a worktree), else the folder it stands in, never a whole home folder, and a
  write outside it opens nothing. What an agent names with `--dir` is taken as it is.
- A site is a `Workbench` on that directory and an `AgentPaneContext`. Only the entries of
  its own agent are given to its bench, and in it only that agent counts as at work, so
  another agent's write in the same folder shows as a change of nobody. The home store is
  the one store: a site has no store, model or terminals of its own.
- It closes when its agent's row is gone (the pane closed, which closing its task does) or
  the agent asks. A window the person closes stays closed (`shut`, kept in the defaults by
  pane) until he asks for it from the agent's row (`AgentWindowButton`, `show`) or the
  agent asks by name. A report older than a minute, as read when the app starts, opens a
  window only for an agent that still works.
- `AgentWindows.frame` puts a window beside the conversation's window where the screen has
  room, never over it then, and each next one a step lower. It comes in without taking the
  keys.
- The seam for the panes is `Stage/AgentPanes.swift`: a pane registers an `AgentPane`
  (its kind, `claims` for the changes that are its own, `offers`, and how its view is made
  from the context). The window owns the row of names (`AgentSide`) and what is in front:
  a change brings the first pane that claims it, unless the person chose a pane in the last
  `Stage.Motion.hands` seconds. The bench tells every change of its agent through
  `Workbench.onChange`, with how it changed (wrote, made, removed, renamed).
- `StageView` is the same view for both of its uses: with a rail (`init(model:bench:)`,
  which only tests and the trace still use, through `AppModel.openProject`) and with an
  agent's panes (`init(bench:agent:)`). The commands of the menu about files act on the
  agent's window in front.

- The editor is Monaco in one `WKWebView` (`EditorBridge`). The page is
  `desktop/web/editor.html`, `editor.css` and `editor.js`, and Monaco's `min/vs` from
  `vendor/monaco-editor`. The app serves both to the page itself over its own scheme
  (`EditorFiles`), so nothing is loaded from a network and the page has an origin for its
  workers. `scripts/bundle` copies them into the app's Resources.
- `EditorBridge` and `editor.js` are the only crossing. The app sends `EditorCommand`s and
  the page sends `EditorEvent`s (`OrchestratorCore/Editor/EditorMessage.swift`), each one
  JSON object with a version. A message of another version or of a kind that is not on the
  list does nothing and is logged. A file's text is text: it is never put into the page as
  HTML, and the page's policy allows no script but its own.
- The page's look is made from the tokens (`EditorLook`): a color for every name Monaco
  knows, so none of its defaults is left, and the same motion scale and curve as the app
  (`Stage.Motion`). The web view is clear and stays hidden until Monaco says it is ready,
  then fades in, so no white or black is seen.
- `Workbench` is what one stage shows: the tree (`TreeModel`, folders read off the main
  thread when they are opened), the tabs, quick open (`FileIndex`, `Fuzzy`), and what
  changed on disk. A project is known by its folder's one canonical name (`PathKey`), which
  is the name the system uses when it says that a file changed.
- Live edits. `ProjectWatcher` hears the system file by file (`FolderWatcher`, FSEvents,
  about 50 ms), leaves out what is ignored (`IgnoreRules`: tool folders by name, and
  `.gitignore` asked of git in batches), takes each file once, and for a file whose text is
  known says the change in hunks of lines (`LineDiff`). `Workbench.take` gives the hunks to
  the page (`apply`), which puts them into the model with `pushEditOperations`, keeps his
  cursor, selection and view where they are, and lays a wash on the new lines that fades.
  The tree is read again once, a moment after a burst.
- Who wrote. The runtime's journal has an `edited` entry for every file an agent's tool
  wrote (`pane.report_edit`, sent by the Claude hook after `Edit`, `Write`, `MultiEdit` and
  `NotebookEdit`). `Attributor` joins a change on disk to the entry for the same file within
  two seconds. The entry often comes a moment after the change, so the flag with the
  agent's name comes then (`flag`). No entry means it changed on disk some other way.
- Him editing. The page gives his text to be written on Command S and one second after
  his last key (`save`), and `Workbench.write` writes it in place. Before it writes it
  looks at the disk, so a write of an agent that the system has not told yet is not
  written over.
- He and an agent in one file. `FileConflict` (pure, a table of states with its test) is
  the rule: text he has not saved is never written over, and what is on disk is never
  written over by his text, unless he says so. A change to a file he has unsaved text
  in waits (`Workbench.held`), and `ChoiceBar` over the editor lets him see both side by
  side, take theirs (one step he can undo) or keep his. Nothing is saved by itself while
  the bar is up. A file deleted under his text keeps the text. Command D shows what
  changed since he last looked at the file (`seenText`: the text when he opened it, left
  it, or last moved in it).
- Command L puts the selected lines into the entry box as a chip (`FileReference`,
  `path:first-last`), which goes with the message as files do. It sends nothing.
- Following. The editor goes to where an agent writes (`Workbench.follow`), and the eye
  is the one switch for all of it (Shift Command F, and its help says in words what the
  editor does). Nothing he does in the editor switches it off: his wheel or click stops
  a glide on its way and keeps the view his for `Stage.Motion.rest`, and the next change
  that lands is gone to again. His cursor and selection are never moved. A change that
  fits is brought into view whole, one larger than the view is shown from its start
  (`glideSpan` in the page), and a way of more than two screens is not flown over: the
  view starts two screens before its end and comes in from there.
- The front, and the line for it. The editor never leaves a file he is at work in
  (unsaved text, or his key, click or wheel within `Stage.Motion.hands`, which the page
  says with `hand`), and it stays `Stage.Motion.stay` with a file it followed to
  (`frontIsFree`). A file that can not come to the front now waits in line
  (`Workbench.waiting`, at most `Stage.lineMost`, the oldest first) and comes when the
  front is free (`advance`). It is never dropped: only a tab that has been in front
  (`shown`) counts its moment and leaves.
- Tabs the agents open. A file an agent writes that has no tab gets one by itself
  (`Workbench.arrived`), in front where the front is free, else behind with its mark.
  It opens on the text of before (what the watcher remembered, or the last commit for a
  first write) and the change comes in as hunks. The tab leaves `Stage.Motion.linger`
  after its last write, counted from when it was in front (`lingers`, `leaves`). Where it
  is in front the editor goes straight to the file that waits in line, and back to where
  he was only when the agent that wrote it works no more (`isWorking`, at most
  `Stage.Motion.patience`), so his own file does not flash between two files of one
  agent. A tab he opened, clicked, moved in or typed in is his and never leaves by
  itself. The agents' tabs are not among those that open again next time, and the
  folders the tree opened for them close again (`TreeModel.lent`). An agent's tab goes
  quietly with a file that is removed and moves with one that is renamed (`renamed`).
  The question about a deleted file is only for a tab of his own.
- Who wrote. A change is an agent's when its `edited` entry claims it (`Attributor`).
  Before that report is there, the only agent at work is taken to have written a change
  of one or two files (`presumed`), and the report confirms it or names another. Many
  files at once (a checkout, a formatter) are nobody's: they open no tab and get no dot.
  The reports of edits reach every window whatever its scope (`SessionStore.onEdits`).
- What stays after a turn. `GitStatus` is read a moment after each change and gives
  every row of the tree its quiet letter (`StageMarks.git`), with ignored rows fainter.
  `Workbench.record` keeps what each agent changed (`StageMarks.changed`), and
  `ChangesList` beside the tabs lists it by agent and then by git. A click opens the
  file beside what it was before that agent (`Workbench.show(_:of:)`).
- Nothing of his is lost. Closing a tab, the window or the project, and quitting, write
  unsaved text first (`Workbench.saveAll`, asked by `windowShouldClose` and
  `applicationShouldTerminate`). A file where an agent's change waits for his choice
  keeps the window open and its bar is pointed at.
- What is no UTF-8 text. A picture is shown as one (`StageTab.Body.image`,
  `PicturePreview`). Text in another encoding is read as that (`FileText.foreign`), shown
  read only and never written.
- What changes with every write (`StageMarks`: the counts of unseen changes, the file an
  agent is in) is an object of its own, watched by the dots and the agents' rows and
  published only when what is drawn changes. A write never draws the window again.
- A file that is open and not in front is not given every write: the app keeps what the
  page holds of each open file (`pageText`) and the newest text of those that are behind,
  and gives the change as hunks when the file is shown, which is also where following
  takes it. So it lands before his eyes, with the wash on all he has not seen.
- The page is renewed. Monaco's page keeps a little of every change it drew for as long as
  it lives (measured in the page alone: about 14 KB a change, more when files change
  places). After `Stage.renewAfter` changes, once he has not touched the editor for
  `Stage.renewRest` seconds and has nothing unsaved, `Workbench` makes a new page out of
  sight, gives it the open files, scrolls it to where the old one stands and puts it in
  its place at once (`EditorHost` takes the new view). The app renews its own lists the
  same way.
- 120 frames a second. WebKit keeps a page near 60 frames a second also on a display that
  shows 120. `EditorBridge.unlockFrames` switches that feature of WebKit off for the
  editor's web view, where WebKit has the switch.
- A file he never typed in keeps no undo history of what agents write (`applyEdits`), a
  file he typed in keeps their changes as steps over his own. No language service runs
  until there is a language server: each would hold every open file in a worker.
- Performance, beyond the rules above. Monaco does what can wait in idle time, which
  WebKit does not have, so the page gives it a short slice after each frame in which he
  did nothing (`installIdle` in `editor.js`). Without that it takes 15 ms at a time.
  Folding is off over 5,000 lines, and nothing works on every key without a language
  server behind it. What changes often in the rail (`CompactAgents`) lives in a scroll
  view that is renewed, as the crew's list is.

- Motion. Every change of state moves on one curve, `Stage.Motion.curve`
  (cubic-bezier 0.2, 0.7, 0.2, 1), in a time of its scale: `quick` for fades and hovers,
  `panel` for panels, bars, cards, rows, tabs and the flag, `hunk` at most for a hunk
  typing in, `wash` for the wash. SwiftUI takes it as `.eased(seconds, value:)`, which
  moves only where `mayEase` holds (someone sees the window and motion is not reduced),
  else the end is there at once. AppKit takes it as `Stage.Motion.fade` (the editor's
  page fading in, a new window) and `Stage.Motion.timing` (the window crossing over to a
  new look, `MainWindow.crossLook`). The page takes the same values from `EditorLook`,
  and following glides to its line on the curve (`glideTo` in `editor.js`), never with
  Monaco's own smooth scroll. The curve is one custom animation (`Stage.Motion.Glide`)
  that tests hold at a share of its time (`Stage.Motion.held`) to draw the frame in the
  middle (`StageMotionTests`). A transition is only on what comes and goes rarely
  (a card, a bar, a chip, a row, a tab). An animation is started by who is there, never
  by what a row says, so a write of an agent starts none. Only the working dot and the
  turning glyph loop.

Escape in the entry box goes back to the editor in a project's window. Stopping the
orchestrator's turn is Command Period there.

## Projects and lanes

A folder that is open is a project of the runtime: a workspace with `project_root` and an
orchestrator of its own in its first pane (`project.open`, see `CLAUDE.md`). The app's part
is in `OrchestratorCore/Projects` and `Stage/AppModel+Projects.swift`.

- `SessionScope` is what one window is about: `.home` or `.project(workspaceID)`.
  `SessionSnapshot.scoped(to:)` keeps only that, after which `masterPane` is the scope's own
  orchestrator by the rule it always had. `SessionStore.scope` applies it where a snapshot is
  taken and to the journal, so rows, questions, the conversation and the entry box of a
  window belong to its project. Never add a second notion of master: scope the snapshot.
- Opening a folder (`AppModel.openProject`) also opens it in the runtime (`attachProject`)
  and sets the scope. A runtime that is not up yet is waited for by its phase. A runtime
  that refuses (an older one) leaves the window on home and says why once. Closing the
  project ends nothing in the runtime.
- Each orchestrator's stream host writes a live file of its own (`SessionScope.liveFile`,
  the same rule as `live_file` in `src/stream_master/mod.rs`).
- A lane is an agent of the window that works in another checkout of the project's
  repository. `LaneSet` maps a lane's file to the project's path and back, over `PathKey`
  (one name for a file through links, `..` and case). `AppModel.lanes` is read again only
  when who works where changes: git is never started on a timer.
- Lanes in the stage (`Stage/Workbench+Lanes.swift`): the workbench watches each lane's
  folder beside the project's (`ProjectWatcher.also`), and a lane's file is a tab by its
  own path. So follow mode, hunks, the conflict bar and saving work on a lane's copy with
  no rule of their own, and nothing is copied between checkouts. `laneLabels` names such a
  tab ("scout's copy"), `copies` is the line under the tabs ("Your checkout / scout /
  fixer", an absent copy faint), and `marks` counts a change in a lane on the project's own
  row of the tree. All three are kept values that change with the tabs, the lanes or a
  change on disk, never computed while drawing, because `PathKey` asks the kernel.
- No window shows a project any more, so what is said here about a window on a project
  holds for the model's own bench, which tests and the stage trace still open
  (`AppModel.openProject`). The runtime's projects (`project.open`, `SessionScope`) stay.

## Settings

`ClaudeHome`, `Transcript` and `JSONText` read what Claude Code keeps. A write goes through
`SafeFile`: over exactly what was read, with a backup and an undo, or not at all.

## Tests

Run everything through `scripts/clean-env` (SwiftPM needs `--disable-sandbox` inside it). It
takes the runtime of the person out of reach and proves that before it runs anything.
`CrewShotsTests` draws the design's scenes, light and dark. `CrewMatrixTests` lays the window
out at every size of `BreakerMatrix`, every count of agents, text size and shape of text, and
judges where its parts are. `ConversationTests` holds the transcript reader, the sentences and
the model names.

The stage's tests are under `Tests/*/Stage`. Each tells what it does as a story (given,
when, then, with times, `Story` in `Tests/Support`), and `scripts/ide-test` keeps the
stories, the pictures and a table of budgets in the folder of the run. `EditorPageTests`
and `EditorApplyTests` drive the real page headless through the bridge. `StageLiveTests`
write real files and look at the real page. `StageMatrixTests` lays the stage out at every
window size and reads it as VoiceOver does. `StagePerfTests` counts frames on the whole
window while agents write files: out of sight it proves that nothing is lost, and in front
on the display (`scripts/stage-perf-visible`, only while nobody is at the Mac, the screen is
unlocked and it is on the charger) every smoothness budget is hard. `StageGrowthTests`
counts what the app and the page hold while agents write for ten minutes. `scripts/ide-e2e`
runs real Claude Code agents in a runtime of its own and judges, from the trace the app
writes in a test run (`StageTrace`), that every edit came to the editor with its agent's
name, and that his unsaved text was never touched.

A picture drawn by a test is no window. What only a window can show is in the script that
`scripts/captures` runs when the person says so.

## The live preview of an agent's app

The Preview pane of an agent's window (`OrchestratorUI/Live`, registered on the seam of
`Stage/AgentPanes.swift` by `LivePane.register()`) shows the agent's frontend running, as
its own dev server serves it. The engine is in `OrchestratorCore/Live` and knows no view.

- `StackDetector` reads a folder: the framework from package.json (Next, Nuxt, SvelteKit,
  Astro, React Router, Remix, Vite, else static HTML), the package manager from the lock
  file, the dev script. In a monorepo it is the package that holds the file the agent
  changed, else a web looking member. A workspace whose own `dev` script names `WEB_PORT`
  is started there with `WEB_PORT` and `API_PORT`, so the frontend has its backend.
- `DevCommand` runs a plain dev script straight from `node_modules/.bin` with the
  framework's own port flags, bound to 127.0.0.1, no browser of its own. Anything else goes
  through the package manager. Vite 8 gets `--bypass-lock`, so the preview's server never
  refuses the agent's own. `NodeVersion` puts the Node of `.nvmrc` or `engines` first on
  PATH (nvm, fnm, Homebrew), and says in words when that Node is not installed.
- `DevServer` is a child of the app, not a pane of the runtime: the preview is what needs
  it, the app chose its port, and its process group ends with the window, the agent
  (`LiveSessions.end(agent:)`), quitting, and even a crash of the app (`ChildProcess`
  keeps a pipe only the app holds, and a shell beside the server ends the group when it
  closes). It installs first where node_modules is missing (never globally), waits until
  the port takes a connection, keeps its log in a file (`LiveSessions.logFolder`), starts
  again after a crash waiting 1, 2, 4, 8, 16 s, and says it keeps stopping after five. A
  pid file lets the next start end a server an app that crashed left behind. A running
  Vite server of the agent in the same checkout (its lock record) is shown instead of a
  second one.
- `ServerOutput` reads what the server prints into one problem in plain words ("Can't find
  ./Buton, imported in src/App.tsx", "Syntax error in app/page.tsx, line 72"), which the next
  good build clears. The page's own errors come from a script the pane puts into every page.
- `RouteMap` says which route a changed file renders: Next app and pages routers,
  SvelteKit, Astro, Nuxt, React Router's `routes.ts` and flat routes, the code routes of a
  Vite app (`<Route path element>`, `{ path, Component }`, lazy imports), and through
  `ImportGraph` the nearest route that imports a component. A route with parameters is gone
  to only where the preview is on a page of its shape, a layout keeps the page.
- `LiveSession` takes the agent's changes: a file the browser shows brings the pane
  forward, goes to its route, or marks what changed. The mark is the page's own: after a
  write, what the page changes for a moment (and the words the write put in, so a full
  reload is marked too, `ChangeHints`) is outlined in a layer that takes no click, and
  fades on the stage's curve.
