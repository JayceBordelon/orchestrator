# The UX test's toolbox, sourced by uxtest-up and the uxtest-* scenario scripts.
# A runtime of its own under /private/tmp/orch-uxtest, the app out of sight on it
# (parked outside every display), scratch projects, stand in agents whose edits are
# reported to the runtime as Claude Code's hook does, and pictures the app draws of its
# own parked window (uxtest-shots.patch, no Screen Recording needed). Nothing here reaches the runtime or the screen of the
# person at the Mac.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
UX=${UX:-/private/tmp/orch-uxtest}
bin=${UX_BIN:-$root/target/release/orchestrator}
app=${UX_APP:-$root/desktop/.build/release/OrchestratorDesktop}
shots=${UX_SHOTS:-$HOME/.local/state/orchestrator-work/kept/ide-uxtest/shots}
trace="$UX/trace"
claude_bin=$(command -v claude 2>/dev/null || echo /usr/local/bin/claude)
clean=(env -i "HOME=$HOME" "USER=$USER" SHELL=/bin/bash LANG=en_US.UTF-8 TERM=xterm-256color
    "PATH=$UX/bin:$(dirname "$claude_bin"):/usr/bin:/bin:/usr/sbin:/sbin"
    "XDG_CONFIG_HOME=$UX/x" "XDG_STATE_HOME=$UX/s" "TMPDIR=$UX/tmp" BASH_SILENCE_DEPRECATION_WARNING=1)
o() { "${clean[@]}" "$bin" "$@"; }
directory() { for name in orchestrator orchestrator-dev; do [ -d "$UX/x/$name" ] && { echo "$UX/x/$name"; return; }; done; }
now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$UX/notes.log"; }

# Commands to the stage of the open project (see StageTrace.swift): open, type, say, stop, follow, dump.
tell() { printf '%s\n' "$@" > "$trace/do.tmp" && mv "$trace/do.tmp" "$trace/do"; sleep "${TELL_WAIT:-0.6}"; }

# The pane of a stand in agent by its name.
pane_of() { grep "^$1 " "$UX/agents" 2>/dev/null | awk '{print $2}' | tail -1; }

# report <agent> <path>: the runtime hears that the agent wrote the file, as the hook says
# it, sent by the stand in agent's own process in its pane (uxtest-agent.pl).
report() {
    local pane path=$2
    pane=$(pane_of "$1")
    [ -n "$pane" ] || { echo "no agent $1" >&2; return 1; }
    case "$path" in /*) ;; *) path="$PROJECT/$path" ;; esac
    printf '%s\n' "printf '{\"id\":\"ux\",\"method\":\"pane.report_edit\",\"params\":{\"pane_id\":\"$pane\",\"source\":\"orchestrator:claude\",\"path\":\"$path\"}}\\n' | nc -U '$(directory)/orchestrator.sock' >> '$UX/reports.log'; echo >> '$UX/reports.log'" > "$UX/cmd/$1.$$.$BASHPID.tmp"
    mv "$UX/cmd/$1.$$.$BASHPID.tmp" "$UX/cmd/$1.$(python3 -c 'import time; print(time.time_ns())')"
}
# write <agent> <path> : writes stdin to the file (atomically, as Claude's Write and Edit do) and reports it.
write() {
    local path=$2
    case "$path" in /*) ;; *) path="$PROJECT/$path" ;; esac
    mkdir -p "$(dirname "$path")"
    # In place, as Claude Code's Write does. UX_ATOMIC=1 writes a temp file and renames it.
    if [ -n "${UX_ATOMIC:-}" ]; then cat > "$path.uxtmp" && mv "$path.uxtmp" "$path"; else cat > "$path"; fi
    echo "$(now) write $1 ${path#"$PROJECT"/}" >> "$UX/writes.log"
    report "$1" "$path"
}
# sub <agent> <path> <python expression on s>: an Edit, the text changed in place.
sub() {
    local path=$2
    case "$path" in /*) ;; *) path="$PROJECT/$path" ;; esac
    python3 -c 'import sys; p=sys.argv[1]; s=open(p, encoding="utf-8", errors="surrogateescape").read(); s=eval(sys.argv[2]); open(p+(".uxtmp" if sys.argv[3] else ""),"w", encoding="utf-8", errors="surrogateescape").write(s)' "$path" "$3" "${UX_ATOMIC:-}" && { [ -z "${UX_ATOMIC:-}" ] || mv "$path.uxtmp" "$path"; }
    echo "$(now) edit $1 ${path#"$PROJECT"/}" >> "$UX/writes.log"
    report "$1" "$path"
}

# shot <name>: a picture of the project's window, drawn by the app itself (uxtest-shots.patch).
shot() {
    [ -n "${UX_NOSHOT:-}" ] && return 0
    mkdir -p "$shots"
    rm -f "$trace/picture-$1.png"
    tell "picture $1"
    for _ in $(seq 300); do [ -s "$trace/picture-$1.png" ] && break; sleep 0.1; done
    sleep 0.2
    [ -s "$trace/picture-$1.png" ] || { echo "no picture $1" >&2; return 1; }
    cp "$trace/picture-$1.png" "$shots/$1.png" && echo "$shots/$1.png"
}
# film <name> <count> <gap s>: pictures in a row, to see motion.
film() {
    local i
    mkdir -p "$shots/film-$1"
    for i in $(seq -w 1 "$2"); do
        printf 'picture f%s-%s\n' "$1" "$i" > "$trace/do.tmp" && mv "$trace/do.tmp" "$trace/do"; sleep "$3"
    done
    sleep 1
    for f in "$trace"/picture-f"$1"-*.png; do mv "$f" "$shots/film-$1/${f##*/picture-f$1-}"; done
    echo "$shots/film-$1"
}
# ask <tag> <command...>: a stage command that answers in reply-<tag>.json, and the answer.
ask() {
    local tag=$1; shift
    rm -f "$trace/reply-$tag.json"
    tell "$*"
    for _ in $(seq 50); do [ -s "$trace/reply-$tag.json" ] && break; sleep 0.1; done
    cat "$trace/reply-$tag.json" 2>/dev/null
}
state() { ask state "page state {\"type\":\"state\"}" | python3 -c 'import json,sys; r=json.load(sys.stdin)["reply"]; r.pop("text",None); print(json.dumps({k:r.get(k) for k in ("active","lines","scrollTop","firstLine","lastLine","dirty","follow","gliding","comparing","flag","open","decorations")}))'; }
# What the trace said since a moment: tail of it as one line a step.
since() { python3 "$here/uxtest-trace" "$trace/trace.jsonl" "${1:-0}"; }
# reset: the project back to its first commit, everything new removed.
reset_project() {
    git -C "$PROJECT" checkout -q -f main && git -C "$PROJECT" reset -q --hard && git -C "$PROJECT" clean -qfd
}
