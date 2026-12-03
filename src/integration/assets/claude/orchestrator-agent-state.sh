#!/bin/sh
# installed by Orchestrator
# managed by Orchestrator; reinstalling or updating the integration overwrites this file.
# add custom hooks beside this file instead of editing it.
# ORCHESTRATOR_RT_INTEGRATION_ID=claude
# ORCHESTRATOR_RT_INTEGRATION_VERSION=14

set -eu

action="${1:-}"
hook_input_file="$(mktemp "${TMPDIR:-/tmp}/orchestrator-claude-hook.XXXXXX")" || exit 0
trap 'rm -f "$hook_input_file"' EXIT HUP INT TERM
cat >"$hook_input_file" 2>/dev/null || true

case "$action" in
  session | edited) ;;
  *) exit 0 ;;
esac

[ "${ORCHESTRATOR_RT_ENV:-}" = "1" ] || exit 0
[ -n "${ORCHESTRATOR_RT_SOCKET_PATH:-}" ] || exit 0
[ -n "${ORCHESTRATOR_RT_PANE_ID:-}" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

ORCHESTRATOR_RT_ACTION="$action" ORCHESTRATOR_RT_HOOK_INPUT_FILE="$hook_input_file" python3 - <<'PY' || exit 0
import json
import os
import random
import socket
import time

source = "orchestrator:claude"
action = os.environ.get("ORCHESTRATOR_RT_ACTION", "")
pane_id = os.environ.get("ORCHESTRATOR_RT_PANE_ID")
socket_path = os.environ.get("ORCHESTRATOR_RT_SOCKET_PATH")
hook_input_file = os.environ.get("ORCHESTRATOR_RT_HOOK_INPUT_FILE")

if not pane_id or not socket_path:
    raise SystemExit(1)

hook_input = {}
if hook_input_file:
    try:
        with open(hook_input_file, encoding="utf-8") as handle:
            content = handle.read()
        if content.strip():
            hook_input = json.loads(content)
    except Exception:
        hook_input = {}

if "CURSOR_VERSION" in os.environ or "cursor_version" in hook_input:
    raise SystemExit(1)
hook_event_name = str(hook_input.get("hook_event_name") or "")
request_id = f"{source}:{int(time.time() * 1000)}:{random.randrange(1_000_000):06d}"

if action == "edited":
    # A file the agent of this pane wrote. The journal keeps it so the app can say who wrote.
    if hook_event_name != "PostToolUse":
        raise SystemExit(1)
    tool_input = hook_input.get("tool_input")
    if not isinstance(tool_input, dict):
        raise SystemExit(1)
    edited_path = tool_input.get("file_path") or tool_input.get("notebook_path")
    if not isinstance(edited_path, str) or not edited_path:
        raise SystemExit(1)
    if not os.path.isabs(edited_path):
        cwd = hook_input.get("cwd")
        if not isinstance(cwd, str) or not os.path.isabs(cwd):
            raise SystemExit(1)
        edited_path = os.path.normpath(os.path.join(cwd, edited_path))
    request = {
        "id": request_id,
        "method": "pane.report_edit",
        "params": {"pane_id": pane_id, "source": source, "path": edited_path},
    }
else:
    request = None

if request is None and hook_event_name != "SessionStart":
    raise SystemExit(1)
is_subagent = bool(hook_input.get("agent_id"))
if request is None and is_subagent:
    raise SystemExit(1)
report_seq = time.time_ns()
session_id = hook_input.get("session_id")
agent_session_id = session_id if isinstance(session_id, str) and session_id else None
transcript_path = hook_input.get("transcript_path")
agent_session_path = transcript_path if isinstance(transcript_path, str) and transcript_path else None
session_start_source = hook_input.get("source") if hook_event_name == "SessionStart" else None
if not isinstance(session_start_source, str) or not session_start_source:
    session_start_source = None
if request is not None:
    pass
elif agent_session_id:
    params = {
        "pane_id": pane_id,
        "source": source,
        "agent": "claude",
        "seq": report_seq,
        "agent_session_id": agent_session_id,
    }
    if agent_session_path:
        params["agent_session_path"] = agent_session_path
    if session_start_source:
        params["session_start_source"] = session_start_source
    request = {
        "id": request_id,
        "method": "pane.report_agent_session",
        "params": params,
    }
else:
    raise SystemExit(1)

try:
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(0.5)
    client.connect(socket_path)
    client.sendall((json.dumps(request) + "\n").encode())
    try:
        client.recv(4096)
    except Exception:
        pass
    client.close()
except Exception:
    pass
PY

# An edit says nothing to Claude. Only a session start gets the rules.
if [ "$action" = "edited" ]; then
  exit 0
fi

# What the session must know, for its role in the runtime. Claude reads this output.
"${ORCHESTRATOR_RT_BIN_PATH:-orchestrator}" rules 2>/dev/null </dev/null || true
