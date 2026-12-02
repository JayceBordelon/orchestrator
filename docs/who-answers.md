# Who answers an agent's question

While an agent asks something, only two can answer: the person at a client that
shows its terminal, and the orchestrator, which passes the person's answer on. The
runtime asks the kernel who a caller is and never believes a request.

- A caller in a pane is that pane's agent. A process that lost its parent still
  belongs to the pane when it is in the pane's session.
- A caller in no pane is the person when the program at the top of its parents was
  started by launchd itself (its session is 1) and is an app in `/Applications` or
  `/System/Applications`, also in Utilities and by the path of its volume, or the login
  over ssh. An app anywhere else, as a build of our own or one in `~/Applications`, is
  nobody. On Linux it, or a parent, must have
  a terminal. What an agent leaves behind with a double fork is nobody.
- tmux or screen started outside of Orchestrator counts as nobody, because an agent
  can start one too.
- An answer that is dropped is said at the client that typed it, with why.
- An agent reports only its own state. A report counts from a process in its pane.

- Who it is, is taken when a connection opens, and no pid is looked up later. Who opened
  it and who sends on it must each be allowed what is asked. A sender that is another
  process and has ended is nobody. A client's connection that another process speaks on
  is closed.

## What this does not stop

A process can give its own connection away. The kernel names only the process that used
the other end last, so when every end is shut before the runtime looks, or the opener
uses the socket right after the other, the opener counts alone. On Linux the kernel names who connected and nobody else, so there
it always does. That needs the opener
to help, and a process that helps could as well send the request itself.


A process of the same user can get itself started by an app, for example with
`open -a` and a terminal and a command, or with AppleScript. Such a program looks like
one the person started, and nothing on a Mac closes this fully. So nothing is silent:

- Every answer is in the journal (`orchestration.history`, kind `answered`) with where
  it came from (`source`) and the process and its parents (`by`).
- Every client that comes to a terminal or takes it over, other than our own app, is a
  step of its own (kind `attached`).

What the person types is not kept, only that they answered and a key or option they
chose. Of everyone else 200 characters are kept, with secrets masked as in Settings. Hiding secrets is a help
and no guarantee. Known to be shown: a value behind an unusual mark or word, one with a tag
between it and its name, and the tokens of makers that have no prefix. What looks like
ordinary text is shown, and a terminal shows all that its program prints.
The journal is readable by the user alone.
