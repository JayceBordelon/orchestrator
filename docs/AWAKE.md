# What keeps this Mac and the agents running

## Decided by Jayce (2026-12-03), over anything below that differs
- The closed lid is held, plugged in only. The release build (desktop/scripts/bundle) has the
  feature lid-live. The app shows one switch, Keep Alive: on sets mode always, display off, lid
  on and lid on battery off; off sets mode off and lets the lid go. On battery a closed lid
  still sleeps the Mac. Asked for in words: "when on I should be able to walk away from my
  laptop and have it closed and it still runs". The first live set is this build.

## Decided by Jayce (2026-12-01)
- The lid part is native, with a guard process, and its bit is always cleared at release.
- The set call is made nowhere until Jayce's own lid session. The test call was asked for and not
  answered, so it stays forbidden. The code for it is built only with a cargo feature that is off.
- Our app replaces Amphetamine: no integration, no detection, no AppleScript, no words about it in
  the app. Jayce removes it themselves. The comparison below is kept as the record of the choice.
- Built: the guard process with a heartbeat (10 s of silence counts as dead), tested with a file in
  place of the Mac's setting. The set call is in the code behind the cargo feature lid-live, which
  is off. It was compiled and never run. Without the feature the app and the command do not offer it.
- Different from the design below: no launchd job. When runtime and guard are killed at once, the
  next start of a runtime clears, by a mark that is written before anything is set. Until then it
  stays on.
- Another app that uses the same kernel bit loses its closed lid mode when ours ends.
- What it does: while agents work, always, for a time or until a time, display on or asleep,
  closed lid, battery floor, state in the menu bar.

Mac14,10 (M2 Pro), macOS 26.5.2 (25F84), kernel xnu-12377.121.10. Read on 2026-12-01.
Marks: [seen] measured here. [source] Apple's published code, tag xnu-12377.121.6 (the tag of
the running kernel is not published) or main. [not tested] nobody closed the lid.

## What ends the work in spite of a hold [seen, pmset -g log]
- An empty battery. No hold of any kind goes on at 0 percent. Only power helps, or stopping early
  with everything written down.
- A closed lid on battery: the Mac slept for real ("Clamshell Sleep").

## a) Idle sleep
- IOPMAssertion PreventUserIdleSystemSleep, display may sleep. No root, no permission.
- [seen] Made by a test process as uid 501, listed by pmset -g assertions, gone within a second
  of SIGKILL of its process. Crash safe by itself.
- It does not stop a closed lid, low battery sleep or the Apple menu.
- Holder: the runtime. Agents live there, and it lives on when the app closes.

## b) Lid closed, no external display
| Way | Root | Signature | Crash | Reboot | On battery | Verdict |
|---|---|---|---|---|---|---|
| Idle or system assertion | no | no | released | released | lid still sleeps | not enough |
| Assertion with AppliesOnLidClose | no | Apple's private entitlement, powerd refuses others [source] | released | released | unknown | impossible for us |
| Root domain kPMSetClamshellSleepState (12) | no check, no entitlement [source], opening works as uid 501 [seen] | no | NOT undone [source] | cleared [source] | ignores the power source [source] | the native way |
| pmset disablesleep | yes | no | stays [inferred] | stays, said to be a saved setting [not checked] | yes [inferred] | refused |
| Privileged helper (SMAppService) | it is the root | a real Developer ID, this Mac has none [seen, 0 identities] | stays unless it cleans up | ours to clean | yes | not now |
| Power Nap | no | no | - | - | not looked into, the log shows dark wakes of 5 to 6 s | not a way [inferred] |
| Amphetamine closed display mode | no | no | Amphetamine's own | cleared | fails when the charger is put in or out, unless Power Protect is installed [its notes] | see below |

Why disablesleep is refused: the kernel checks it before low battery and heat
(checkSystemSleepAllowed, userDisabledAllSleep first) [source], so with it the Mac does not even
sleep at 1 percent or when too hot. The clamshell bit is safer: low battery and thermal
emergency still put the Mac to sleep with it set [source].

Facts about the clamshell bit that decide the design:
1. One bit, no counting, shared by powerd, Amphetamine and us (kClamshellSleepDisablePowerd)
   [source]. Whoever clears it clears it for all. If we clear it while Amphetamine's closed
   display mode is on, we break that. If Amphetamine ends, ours is gone too.
2. It cannot be read back. AppleClamshellCausesSleep is only refreshed on lid and display events
   [source]. It reads No on this Mac now, which fits Amphetamine having set it but does not prove it.
3. powerd writes it too, on changes of desktop mode and some assertions, not in dark wake
   [source]. A clear while the lid is closed sleeps the Mac at once. That is the likely cause of
   Amphetamine's failure at the charger, which its notes admit for Apple silicon. Not proven here.
4. Closing the connection does not undo it, so the runtime's death leaves it on until someone
   clears it or the Mac restarts. powerd's own restart does not clear it either.

So the native lid part needs a guard: a tiny second process (same binary) that holds a pipe to the
runtime, sets the bit, and clears it at end of file. Runtime killed: cleared within a second.
Guard killed: the runtime clears. Both killed at once: a launchd job (dev.orchestrator.*) that clears at
its start, and the next start of any runtime clears. Restart of the Mac: the kernel starts with it
off. Panic or power loss: same [inferred]. Left open: both killed by SIGKILL and launchd removed by hand.

## Amphetamine against native
| | Amphetamine | Native |
|---|---|---|
| Installed | yes, 5.3.2, holds system and display assertions [seen] | always |
| What Jayce must allow | Automation, "Orchestrator wants to control Amphetamine", once per calling program, a dialog. Asked from the runtime it names the runtime's responsible program, perhaps the terminal. Not tested, it would put a dialog on the screen | nothing |
| Lid API | enable closed display mode, shows a warning dialog the first time unless turned off before (sdef). Changes the global preference when no session is on | one call |
| Starting a session | start new session ENDS any session that exists, Triggers included (sdef). So it would end Jayce's | touches no one |
| Read | session is active, time remaining, closed display mode enabled | our own state |
| Charger in or out with lid closed | fails on Apple silicon without Power Protect [its notes]. Power Protect is not installed here [seen: no script, no sudoers file] | same kernel bit, same risk, we can set it again on a power event, [not tested] |
| Crash | not known, the bit is not undone by the kernel either [source] | guard above |
| Battery floor, heat | its own setting, not ours to rely on | ours |

Which processes hold the idle assertion can be read without any permission (pmset -g assertions,
IOPMCopyAssertionsByProcess), so "Amphetamine is holding" can be shown without Automation.

## Choice I recommend
- Native for everything, Amphetamine is never started, ended or changed.
- When Amphetamine holds an assertion we know it without permission. Then: we keep our own idle
  assertion (they add up, no conflict). For the lid: while an Amphetamine session is on and our
  lid switch is on, we set the bit but do NOT clear it ourselves at release, because clearing
  would undo Jayce's closed display mode. The bit then stays as Amphetamine's session wants it,
  and is cleared by its end or, if it was not in closed display mode, stays on until restart or
  until the next release with no Amphetamine session. That one case is a real risk of a stuck bit
  (a closed Mac that stays awake). The alternative is to clear always and accept that closed
  display mode stops when our agents finish. I recommend clear always: stuck on is heat and
  battery, stuck off is only Amphetamine's lid feature, and Amphetamine can be told to start again.
- Decision needed: clear always (my recommendation), or skip the lid part while Amphetamine has a
  session (no conflict at all, but then Jayce's normal setup never uses ours).
- 'pmset disablesleep', a root helper and Power Protect are out.

## Can not be tested without Jayce closing the lid
1. Whether the call works on 26.5.2 at all. I did not make the set call: it changes a live
   kernel flag that Amphetamine may be using, and it can not be read back to restore.
2. Whether Wi-Fi and Claude go on with the lid closed, on power and on battery.
3. Charger in and out with the lid closed.
4. Heat in a closed Mac. The kernel still sleeps at thermal emergency [source].
5. That the screen locks: not touched, we change no lock or display setting. The display turns
   off at the closed lid by itself.

## c) Sleep and the agents [seen]
- Sessions with a background command or watcher went on by themselves at the wake.
- A turn that the sleep cut off ends with an error, "API Error: Your computer went to sleep
  mid-response. The response above may be incomplete.", or with one of the connection. Its
  agent then stands until something is sent to it.
- So: an agent that stands at such an error after a wake is told to go on by the runtime. The
  runtime sees it on the agent's own screen and reads no transcript.
- Cost of 8 hours asleep: one full context written to the cache again for each agent.
- Sleep and wake are already heard (HostPowerEvent, src/platform/macos/power.rs), but only the
  client uses it, to reconnect. The server does nothing with it, and the app has didWake. The
  server's task watch wakes agents that stand with work left, 60 s after their turn ended and at
  most every 20 minutes, and only agents that reported n/m. (An earlier text here said there was
  no wake handling at all. That was wrong.)
- Built: src/after_sleep.rs. A sleep is what the clock that goes on in a sleep gained over the one
  that stands still, so a loop that hung is no sleep. Only who worked at the sleep and stands at the
  error is told, never the orchestrator, never after anything was typed there.
- A wait that an agent declared for its own job counts as work, with n below m, for at most two
  hours. A forgotten `task resume` holds to the end of that time. Each new wait counts anew.

- Known errors are prompted. "Not logged in", and any line we do not know where such an error stands,
  is told to the person alone, "may be cut off". Nobody saw these errors on a screen: where Claude
  puts them and how they begin is unproven until one real sleep, and changes with its version.

## Guards (from brief 3), decided here
Battery below 20 percent on battery: let go, save layout and sessions, tell Jayce. 40 percent
warning. Thermal serious or critical: let go of the lid part. Lid on battery: own switch, off.
Turning anything on: person only. Agents: read. Person check: docs/who-answers.md.
With the floor the hold ends at 20 percent and not at 1.
Amphetamine's own assertion would still have kept the Mac awake, our floor does not end it.

## Sources
- Apple xnu: https://github.com/apple-oss-distributions/xnu (RootDomainUserClient.cpp,
  IOPMrootDomain.cpp), PowerManagement: https://github.com/apple-oss-distributions/PowerManagement
  (pmconfigd/PMAssertions.c), IOKitUser (IOPMLibPrivate.h), the SDK's IOPM.h and IOPMLibDefs.h
- Amphetamine: sdef of the installed app, https://apps.apple.com/app/amphetamine/id937984704,
  https://github.com/x74353/Amphetamine-Power-Protect (its script was not read)
- This Mac: pmset -g, -g log, -g custom, -g assertions, ioreg, codesign

## The guard as it is built (src/awake/guard.rs)
- A thread of the runtime feeds the guard, the server's loop never waits for it. It feeds only while
  the loop looked within the last 10 s, so a loop that hangs alone lets the lid go too, after at
  most about 20 s (10 s to notice, 10 s of silence).
- Late is not dead. The guard is ended only when it is gone, refuses, or says nothing for 10 s.
  After a failure the next try waits 1 s, then twice as long each time, up to 60 s.
- A clear that fails is tried again in the same way. Until it works it is shown as NOT released, and
  the person is told, again every 5 minutes. A build that finds the mark of another and can not
  clear it says to restart the Mac.
- Each order to set, each answer, each release and each failure is a step in the journal. What a
  guard clears after its runtime was killed is written down only by the next start.

## Who may hold the lid
- The person switches it on, in the app or the command. It is off after every start that is not an
  upgrade, whatever awake.json says. An upgrade carries it in its own message, not in the file.
- The guard sets nothing unless the listener of the runtime's socket is its parent and runs the same
  program, and that runtime says it started exactly this process. The runtime knows its one guard by
  pid and start, and compares what the kernel says of the connection. A program in a pane is told no,
  ends, and touches nothing.
- The write end of the pipe can get into the program of a pane that is started in the same moment.
  It can then feed the guard while the runtime lives, and the guard sees the runtime's end only by
  10 s of silence instead of by the end of the pipe, and not while it is fed.
- This is no wall. A program of the same user can listen on a socket that says yes and become this
  program by exec with a guard below it. It can start a runtime of its own, with its own socket,
  or make the kernel call itself, because the kernel asks nobody. It can also write awake.json, so
  the other settings (mode, display) count at the next start as that file says.

## A battery or heat at its edge
Let go under 20 percent, held again from 25. After heat, held again when it was cool for a minute.

## Two runtimes, and an upgrade with the lid held
They share one setting. Whoever releases clears it for the other, which sets it again at its next
beat, about a second at most when its guard answers at once. For that time a closed lid is not held,
and the Mac may sleep. The same in an upgrade: the old runtime clears when it ends, after the new one
has set it. Upgrade with the lid open. The test uses a file in place of the Mac's setting, what the
Mac does in that gap was not seen. The mark is written again by the new runtime, so a double kill
after an upgrade is still cleared at the next start.
