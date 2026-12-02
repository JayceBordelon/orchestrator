"""The rename of a whole setup, on a home that is made here."""
import fcntl
import hashlib
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("rename-everything")
BINARY = """#!/bin/sh
case "$*" in
  --version) echo "Orchestrator 1.0.0" ;;
  "task stop-hook --who-wakes") echo runtime ;;
  "rules agent") echo "rules of the product" ;;
  "integration install claude")
    sed -i.x s/build-agent-state/orchestrator-agent-state/ "$HOME/.claude/settings.json" && rm "$HOME/.claude/settings.json.x"
    echo new > "$HOME/.claude/hooks/orchestrator-agent-state.sh" ;;
  "skill install teardown") echo new > "$HOME/.claude/skills/teardown/SKILL.md" ;;
  "config bypass-permissions") grep -q "bypass_permissions = true" "$HOME/.config/orchestrator/config.toml" 2>/dev/null && echo on || echo off ;;
  "config bypass-permissions off")
    sed -i.x '/^bypass_permissions/d' "$HOME/.config/orchestrator/config.toml" && rm "$HOME/.config/orchestrator/config.toml.x"
    echo "bypass_permissions = false" >> "$HOME/.config/orchestrator/config.toml" ;;
  "config bypass-permissions on") echo "bypass_permissions = true" >> "$HOME/.config/orchestrator/config.toml" ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
"""


SETTINGS = json.dumps({"hooks": {"SessionStart": [
    {"hooks": [{"command": "bash build-agent-state.sh"}]},
    {"hooks": [{"command": "bash '/h/.claude/hooks/orchestrator-context.sh'"}]},
], "Stop": [{"hooks": [{"command": "~/.local/bin/build-task stop-hook"}]}]}}, indent=2) + "\n"


def module():
    namespace = {"__name__": "rename_everything", "__file__": str(SCRIPT)}
    exec(compile(SCRIPT.read_text(), str(SCRIPT), "exec"), namespace)
    return namespace


class RenameTest(unittest.TestCase):
    def setUp(self):
        # Short, because sockets live in it.
        holder = tempfile.TemporaryDirectory(dir="/tmp", prefix="rn-")
        self.addCleanup(holder.cleanup)
        self.home = Path(holder.name).resolve() / "h"
        self.binary = Path(holder.name) / "new"
        self.binary.write_text(BINARY)
        self.binary.chmod(0o755)
        code = module()
        for path, text in {
            ".local/bin/build": "old binary",
            ".local/bin/build-progress": 'b="$HOME/.local/bin/build"\npane=${BUILD_RT_PANE_ID:?run this inside a build pane}\n',
            ".local/bin/build-task": 'STATE = HOME + "/.local/state/build-work"\n',
            ".zshrc.d/tooling.zsh": "before\n" + code["CCD_OLD"] + "\n" + code["SHELL_OLD"] + "after\n",
            ".zshrc.d/build-master.md": "# You are the build master session\nRun `build agent list`, then `build-task watch`.\n",
            ".zshrc.d/build-agent.md": "Report `build-progress 1 2`. Remove build leftovers.\n",
            ".claude/hooks/build-agent-state.sh": "old hook\n",
            ".claude/hooks/orchestrator-context.sh": "cat ~/.zshrc.d/build-agent.md; \"$HOME/.local/bin/build-task\" 2>&1\n",
            ".claude/settings.json": SETTINGS,
            ".claude/skills/teardown/SKILL.md": "old skill\n",
            ".claude/projects/-x/memory/a.md": "Read `build --skill`. See [[build-agent-delegation]]. Always `npm run build`.\n",
            ".claude/projects/-x/memory/build-renamed-orchestrator.md": "`build agent` was its name\n",
            ".config/build/config.toml": "theme = 1\n",
            ".local/state/build-work/tasks/a.json": "{}\n",
            ".local/state/build/handoffs/a.md": "x\n",
        }.items():
            full = self.home / path
            full.parent.mkdir(parents=True, exist_ok=True)
            full.write_text(text)
        for name in ("progress", "task"):
            (self.home / f".local/bin/build-{name}").chmod(0o755)
        project = self.home / "Personal/vcer"
        project.mkdir(parents=True)
        for argv in (["init", "-q"], ["commit", "-q", "--allow-empty", "-m", "x"], ["worktree", "add", "-q", "-b", "server", "../vcer-server"]):
            subprocess.run(["git", "-C", project, "-c", "user.name=t", "-c", "user.email=t@t", *argv], check=True)
        key = re.sub(r"[^A-Za-z0-9]", "-", str(self.home))
        self.sessions = self.home / f".claude/projects/{key}-Personal-vcer/s.jsonl"
        self.sessions.parent.mkdir(parents=True)
        self.sessions.write_text("{}")

    def call(self, what, ok=True):
        done = subprocess.run(
            [SCRIPT, what, "--home", self.home, "--binary", self.binary], capture_output=True, text=True)
        self.assertEqual(done.returncode == 0, ok, done.stdout + done.stderr)
        return done.stdout + done.stderr

    def text(self, path):
        return (self.home / path).read_text()

    def tree(self):
        """Everything but git's own files and the journal."""
        found = {}
        for folder, folders, files in os.walk(self.home):
            folders[:] = [f for f in folders if f not in (".git", "orchestrator-rename")]
            for name in folders + files:
                path = os.path.join(folder, name)
                if os.path.islink(path):
                    found[path] = os.readlink(path)
                elif os.path.isfile(path) and name != ".git":
                    found[path] = (hashlib.sha256(Path(path).read_bytes()).hexdigest(), os.stat(path).st_mode)
        return found

    def runtime_moves_its_folder(self):
        config = self.home / ".config"
        (config / "build").rename(config / "orchestrator")
        (config / "build").symlink_to("orchestrator")

    def both_stages(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        self.call("--apply")

    def test_plan_changes_nothing_in_either_stage(self):
        before = self.tree()
        self.assertIn("stage 2", self.call("--plan"))
        self.assertEqual(self.tree(), before)
        self.call("--apply")
        self.runtime_moves_its_folder()
        before = self.tree()
        self.call("--plan")
        self.assertEqual(self.tree(), before)

    def test_a_runtime_that_wakes_nobody_is_refused_in_both_stages(self):
        silent = BINARY.replace("--who-wakes\") echo runtime", "--who-wakes\") true")
        self.binary.write_text(silent)
        before = self.tree()
        self.assertIn("stay stopped", self.call("--apply", ok=False))
        self.assertEqual(self.tree(), before)
        self.binary.write_text(BINARY)
        self.call("--apply")
        self.runtime_moves_its_folder()
        (self.home / ".local/bin/orchestrator").write_text(silent)
        before = self.tree()
        self.assertIn("stay stopped", self.call("--apply", ok=False))
        self.assertEqual(self.tree(), before)

    def test_the_first_stage_is_only_the_command(self):
        before = self.tree()
        self.assertIn("start `orchestrator` once", self.call("--apply"))
        changed = {os.path.relpath(p, self.home) for p in set(before) ^ set(self.tree())}
        changed |= {os.path.relpath(p, self.home) for p, v in self.tree().items() if before.get(p, v) != v}
        self.assertEqual(changed, {".local/bin/build", ".local/bin/orchestrator", ".local/bin/build-before-orchestrator"})
        self.assertEqual(os.readlink(self.home / ".local/bin/build"), "orchestrator")
        self.assertEqual(self.text(".local/bin/build-before-orchestrator"), "old binary")

    def test_everything_has_its_new_name_and_the_old_paths_lead_there(self):
        self.both_stages()
        for old, new in {
            ".zshrc.d/build-master.md": ".zshrc.d/orchestrator.md",
            ".zshrc.d/build-agent.md": ".zshrc.d/orchestrator-agent.md",
            ".local/state/build-work/tasks/a.json": ".local/state/orchestrator-work/tasks/a.json",
            "Personal/vcer/.git/HEAD": "Personal/orchestrator/.git/HEAD",
        }.items():
            self.assertEqual(self.text(old), self.text(new))
        self.assertIn("orchestrator() {", self.text(".zshrc.d/tooling.zsh"))
        self.assertIn('build() { orchestrator "$@" }', self.text(".zshrc.d/tooling.zsh"))
        self.assertEqual(self.text(".zshrc.d/orchestrator.md"),
                         "# You are the orchestrator session\nRun `orchestrator agent list`, then `orchestrator task watch`.\n")
        self.assertEqual(self.text(".zshrc.d/orchestrator-agent.md"),
                         "Report `orchestrator progress 1 2`. Remove build leftovers.\n")
        for name in ("progress", "task"):
            script = self.home / f".local/bin/build-{name}"
            self.assertTrue(os.access(script, os.X_OK))
            self.assertIn(f'orchestrator" {name} "$@"', script.read_text())
        self.assertEqual(self.text(".claude/hooks/orchestrator-context.sh"),
                         'cat ~/.zshrc.d/orchestrator-agent.md; "$HOME/.local/bin/orchestrator" task 2>&1\n')
        settings = self.text(".claude/settings.json")
        self.assertIn("orchestrator task stop-hook", settings)
        self.assertNotIn("build-", settings)
        # The rules come once, from the runtime, and they are Jayce's own.
        self.assertNotIn("orchestrator-context", settings)
        self.assertEqual(len(json.loads(settings)["hooks"]["SessionStart"]), 1)
        self.assertEqual(self.text(".config/orchestrator/rules/agent.md"),
                         "<!-- instead of the rules of Orchestrator -->\n"
                         "Report `orchestrator progress 1 2`. Remove build leftovers.\n")
        self.assertIn("~/.zshrc.d/orchestrator.md", self.text(".config/orchestrator/rules/orchestrator.md"))
        self.assertEqual(self.text(".claude/projects/-x/memory/a.md"),
                         "Read `orchestrator --skill`. See [[build-agent-delegation]]. Always `npm run build`.\n")
        self.assertIn("`build agent`", self.text(".claude/projects/-x/memory/build-renamed-orchestrator.md"))
        self.assertIn("bypass_permissions = true", self.text(".config/orchestrator/config.toml"))
        self.assertEqual(self.sessions.read_text(), "{}")
        self.assertTrue((self.sessions.parent.parent / (self.sessions.parent.name[:-4] + "orchestrator")).is_dir())
        out = subprocess.run(["git", "-C", self.home / "Personal/orchestrator-server", "status", "--short", "--branch"],
                             capture_output=True, text=True, check=True).stdout
        self.assertIn("## server", out)

    def test_applied_twice_changes_nothing_more(self):
        self.both_stages()
        before = self.tree()
        self.call("--apply")
        self.assertEqual(self.tree(), before)

    def test_undo_takes_back_every_byte(self):
        before = self.tree()
        self.both_stages()
        self.call("--undo")
        after = self.tree()
        # The runtime moved its own folder.
        moved = str(self.home / ".config")
        self.assertEqual({p: v for p, v in after.items() if not p.startswith(moved)},
                         {p: v for p, v in before.items() if not p.startswith(moved)})
        self.assertNotIn("bypass", self.text(".config/build/config.toml"))
        self.assertFalse((self.home / ".config/orchestrator/rules").exists())
        subprocess.run(["git", "-C", self.home / "Personal/vcer-server", "status"], check=True, capture_output=True)
        self.assertIn("nothing to take back", self.call("--undo"))

    def test_undo_of_the_first_stage_alone(self):
        before = self.tree()
        self.call("--apply")
        self.call("--undo")
        self.assertEqual(self.tree(), before)

    def test_undo_refuses_when_a_file_was_changed_since(self):
        self.both_stages()
        path = self.home / ".zshrc.d/tooling.zsh"
        path.write_text(path.read_text() + "mine\n")
        before = self.tree()
        self.assertIn("was changed after the rename", self.call("--undo", ok=False))
        self.assertEqual(self.tree(), before)

    def test_refuses_while_an_old_runtime_stands_and_takes_no_connection(self):
        # A server that is stopped refuses connections once enough wait, as a dead one does.
        code = ("import socket,sys,time\ns=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1])\n"
                "s.listen(1);print(1,flush=True);time.sleep(60)")
        for name in ("build.sock", "build-client.sock", "sessions/work/build.sock"):
            path = self.home / ".config/build" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            server = subprocess.Popen([sys.executable, "-I", "-c", code, str(path)], stdout=subprocess.PIPE)
            try:
                server.stdout.readline()
                server.send_signal(signal.SIGSTOP)
                full = False
                for _ in range(200):
                    probe = socket.socket(socket.AF_UNIX)
                    probe.setblocking(False)
                    try:
                        probe.connect(str(path))
                    except ConnectionRefusedError:
                        full = True
                        break
                    except OSError:
                        pass
                    finally:
                        probe.close()
                before = self.tree()
                said = self.call("--apply", ok=False)
                self.assertEqual(self.tree(), before, name)
                if sys.platform == "darwin":
                    self.assertTrue(full, name)
                    self.assertIn(f"process {server.pid}", said, name)
                    self.assertIn("nothing was ended", said, name)
            finally:
                server.kill()
                server.wait()
                server.stdout.close()
                path.unlink()
        # And goes on when nothing has one, whatever file a dead one left.
        left = socket.socket(socket.AF_UNIX)
        left.bind(str(self.home / ".config/build/build.sock"))
        left.close()
        self.call("--apply")

    def test_refuses_while_an_old_runtime_is_up(self):
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.bind(str(self.home / ".config/build/build.sock"))
        server.listen(1)
        before = self.tree()
        self.assertIn("a runtime of the old name is up", self.call("--apply", ok=False))
        self.assertEqual(self.tree(), before)

    def test_refuses_what_it_does_not_know_before_it_changes_anything(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        for path, text, why in [
            (".zshrc.d/build-agent.md", "Start build and wait.\n", "lines I do not know"),
            (".zshrc.d/tooling.zsh", "build() { mine }\n", "exactly once"),
            (".zshrc.d/orchestrator.md", "mine\n", "already there"),
            ("Library/LaunchAgents/dev.build.server.plist", "", "unexpected"),
        ]:
            full = self.home / path
            was = full.read_text() if full.exists() else None
            full.parent.mkdir(parents=True, exist_ok=True)
            full.write_text(text)
            before = self.tree()
            self.assertIn(why, self.call("--apply", ok=False), path)
            self.assertEqual(self.tree(), before, path)
            full.unlink() if was is None else full.write_text(was)
        self.call("--apply")

    def test_refuses_while_a_process_stands_in_the_project(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        standing = subprocess.Popen(["sleep", "30"], cwd=self.home / "Personal/vcer")
        try:
            before = self.tree()
            self.assertIn("stand in the project", self.call("--apply", ok=False))
            self.assertEqual(self.tree(), before)
        finally:
            standing.kill()
            standing.wait()

    def test_plan_says_who_wakes_and_that_rules_come_once(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        (self.home / ".local/state/build-work/tasks/.watch").write_text("s 1")
        plan = self.call("--plan")
        self.assertIn("from here only the runtime wakes agents", plan)
        self.assertIn('-            "command": "bash \'/h/.claude/hooks/orchestrator-context.sh\'"', plan)
        self.assertIn("write ~/.config/orchestrator/rules/agent.md, new:", plan)

    def test_refuses_while_a_watch_of_before_runs(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        path = self.home / ".local/state/build-work/tasks/.watch"
        path.write_text("session 4711")
        with path.open() as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            before = self.tree()
            self.assertIn("a build-task watch of before runs (session 4711)", self.call("--apply", ok=False))
            self.assertEqual(self.tree(), before)
        self.call("--apply")

    def test_refuses_settings_it_would_have_to_reformat(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        path = self.home / ".claude/settings.json"
        path.write_text(json.dumps(json.loads(path.read_text())))
        before = self.tree()
        self.assertIn("not written as I would", self.call("--apply", ok=False))
        self.assertEqual(self.tree(), before)

    def test_refuses_rules_that_are_there(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        own = self.home / ".config/orchestrator/rules/agent.md"
        own.parent.mkdir()
        own.write_text("mine")
        before = self.tree()
        self.assertIn("already there", self.call("--apply", ok=False))
        self.assertEqual(self.tree(), before)

    def test_a_binary_of_another_product_is_refused(self):
        self.binary.write_text("#!/bin/sh\necho build 0.9.5\n")
        self.assertIn("says it is", self.call("--apply", ok=False))

    def stopped(self, what, at):
        """A run that stops at a step. False when it has fewer steps."""
        done = subprocess.run(
            [SCRIPT, what, "--home", self.home, "--binary", self.binary], capture_output=True, text=True,
            env={**os.environ, "ORCHESTRATOR_RENAME_STOP_AT": str(at)})
        self.assertIn(done.returncode, (0, 77), done.stdout + done.stderr)
        return done.returncode == 77

    def renewed(self):
        """The same home, as it was made."""
        self.doCleanups()
        self.setUp()

    def without_config(self, tree):
        return {p[len(str(self.home)):]: v for p, v in tree.items() if not p.startswith(str(self.home / ".config"))}

    def stop_everywhere(self, first, then):
        """Every step with RENAME_EVERY_STEP=1, which takes minutes. Every ninth otherwise,
        from another one each day."""
        every = bool(os.environ.get("RENAME_EVERY_STEP"))
        at = 0 if every else time.localtime().tm_yday % 9
        while True:
            at += 1 if every else 9
            self.renewed()
            before = self.without_config(self.tree())
            if first(at):
                break
            then(at)
            self.assertEqual(self.without_config(self.tree()), before, f"stopped at {at}")
            self.assertNotIn("true", self.text(".config/orchestrator/config.toml"), f"stopped at {at}")
            self.assertFalse((self.home / ".config/orchestrator/rules").exists(), f"stopped at {at}")
            left = [p for p in self.tree() if p.endswith(".rename-tmp")]
            self.assertEqual(left, [], f"stopped at {at}")
            for name in ("vcer", "vcer-server"):
                subprocess.run(["git", "-C", self.home / "Personal" / name, "status"], check=True, capture_output=True)
            self.assertIn("nothing to take back", self.call("--undo"))
        self.assertGreater(at, 10)

    def stage_two_stopped(self, at):
        self.call("--apply")
        self.runtime_moves_its_folder()
        return not self.stopped("--apply", at)

    def test_stopped_at_any_step_it_can_be_undone(self):
        self.stop_everywhere(self.stage_two_stopped, lambda at: self.call("--undo"))

    def test_stopped_at_any_step_it_goes_on_and_can_be_undone(self):
        def then(at):
            self.call("--apply")
            whole = self.text(".claude/settings.json")
            self.assertNotIn("build-", whole, at)
            self.assertNotIn("orchestrator-context", whole, at)
            for old, new in ((".zshrc.d/build-agent.md", ".zshrc.d/orchestrator-agent.md"),
                             (".local/state/build-work/tasks/a.json", ".local/state/orchestrator-work/tasks/a.json"),
                             ("Personal/vcer-server/.git", "Personal/orchestrator-server/.git")):
                self.assertEqual(self.text(old), self.text(new), at)
            subprocess.run(["git", "-C", self.home / "Personal/orchestrator-server", "status"], check=True, capture_output=True)
            before = self.tree()
            self.call("--apply")
            self.assertEqual(self.tree(), before, at)
            self.call("--undo")
        self.stop_everywhere(self.stage_two_stopped, then)

    def test_stopped_at_any_step_nothing_of_the_persons_is_lost(self):
        """They change their settings and add a hook between the stop and what comes next."""
        for again in (False, True):
            every = bool(os.environ.get("RENAME_EVERY_STEP"))
            at = 0 if every else time.localtime().tm_yday % 9
            while True:
                at += 1 if every else 9
                self.renewed()
                if self.stage_two_stopped(at):
                    break
                path = self.home / ".claude/settings.json"
                data = json.loads(path.read_text())
                data["permissions"] = {"deny": ["mine"]}
                path.write_text(json.dumps(data, indent=2) + "\n")
                hook = path.parent / "hooks/mine.sh"
                hook.write_text("mine\n")
                if again:
                    self.call("--apply")
                said = self.call("--undo")
                self.assertEqual(hook.read_text(), "mine\n", at)
                after = json.loads(path.read_text())
                if "permissions" not in after:
                    self.assertIn("as it was is kept in", said, at)
                    aside = (self.home / ".local/state/orchestrator-rename/backup").glob("*settings.json.aside*")
                    self.assertTrue(any("mine" in p.read_text() for p in aside), at)
                    after = json.loads(path.read_text())
                commands = json.dumps(after)
                self.assertIn("build-agent-state", commands, at)
                self.assertNotIn("orchestrator-agent-state", commands, at)
                self.assertIn("build-task stop-hook", commands, at)
                self.assertIn("orchestrator-context", commands, at)

    def test_the_first_stage_stopped_at_any_step(self):
        at = 0
        while True:
            at += 1
            for again in (False, True):
                self.renewed()
                before = {p[len(str(self.home)):]: v for p, v in self.tree().items()}
                if not self.stopped("--apply", at):
                    self.assertGreater(at, 5)
                    return
                if again:
                    self.call("--apply")
                    self.assertEqual(os.readlink(self.home / ".local/bin/build"), "orchestrator")
                self.call("--undo")
                after = {p[len(str(self.home)):]: v for p, v in self.tree().items()}
                self.assertEqual(after, before, f"{at} {again}")

    def test_an_undo_stopped_at_any_step_goes_on(self):
        def first(at):
            self.both_stages()
            return not self.stopped("--undo", at)
        self.stop_everywhere(first, lambda at: self.call("--undo"))

    def test_a_write_or_a_move_that_fails_can_be_undone(self):
        for folder in (".claude/hooks", "Personal", ".claude", ".zshrc.d", ".local/bin"):
            self.renewed()
            before = self.without_config(self.tree())
            self.call("--apply")
            self.runtime_moves_its_folder()
            os.chmod(self.home / folder, 0o555)
            self.call("--apply", ok=False)
            os.chmod(self.home / folder, 0o755)
            self.call("--undo")
            self.assertEqual(self.without_config(self.tree()), before, folder)

    def test_undo_turns_permission_questions_back_on(self):
        config = ".config/orchestrator/config.toml"
        for there, later in ((True, ""), (False, ""), (True, "mine = 2\n"), (False, "mine = 2\n")):
            self.renewed()
            if not there:
                (self.home / ".config/build/config.toml").unlink()
            self.both_stages()
            self.assertIn("bypass_permissions = true", self.text(config))
            if later:
                with (self.home / config).open("a") as file:
                    file.write(later)
            self.call("--undo")
            path = self.home / config
            text = path.read_text() if path.exists() else ""
            self.assertNotIn("true", text, (there, later))
            self.assertEqual("theme = 1" in text, there)
            self.assertIn(later, text)
            self.assertEqual(path.exists(), there or bool(later))

    def test_undo_keeps_what_came_after(self):
        before = self.text(".claude/settings.json")
        self.both_stages()
        path = self.home / ".claude/settings.json"
        data = json.loads(path.read_text())
        data["permissions"] = {"deny": ["Bash(rm:*)"]}
        data["hooks"]["SessionStart"].append({"hooks": [{"command": "mine"}]})
        data["hooks"]["PreToolUse"] = [{"hooks": [{"command": "also mine"}]}]
        hooks = self.home / ".claude/hooks"
        (hooks / "mine.sh").write_text("mine\n")
        (hooks / "build-agent-state.sh").chmod(0o700)
        # Written in one line, and as it was.
        for indent in (None, 2):
            path.write_text(json.dumps(data, indent=indent))
            kept = self.tree()
            self.assertIn(str(path), kept)
        self.call("--undo")
        after = json.loads(path.read_text())
        self.assertEqual(after["permissions"], {"deny": ["Bash(rm:*)"]})
        self.assertEqual(after["hooks"]["PreToolUse"], [{"hooks": [{"command": "also mine"}]}])
        starts = [g["hooks"][0]["command"] for g in after["hooks"]["SessionStart"]]
        self.assertEqual(sorted(starts), sorted(
            [g["hooks"][0]["command"] for g in json.loads(before)["hooks"]["SessionStart"]] + ["mine"]))
        self.assertEqual(after["hooks"]["Stop"], json.loads(before)["hooks"]["Stop"])
        self.assertEqual((hooks / "mine.sh").read_text(), "mine\n")
        self.assertEqual((hooks / "build-agent-state.sh").read_text(), "old hook\n")
        self.assertFalse((hooks / "orchestrator-agent-state.sh").exists())

    def test_undo_refuses_what_it_can_not_take_apart_and_changes_nothing(self):
        self.both_stages()
        path = self.home / ".claude/settings.json"
        text = path.read_text()
        for changed in (text.replace("orchestrator-agent-state", "orchestrator-agent-state-mine"), "not json"):
            path.write_text(changed)
            before = self.tree()
            self.assertIn("was changed after the rename", self.call("--undo", ok=False))
            self.assertEqual(self.tree(), before)
        path.write_text(text)
        self.call("--undo")

    def test_what_stood_there_while_our_program_stopped_is_kept_aside(self):
        self.call("--apply")
        self.runtime_moves_its_folder()
        path = self.home / ".claude/settings.json"
        at = 0
        while True:
            at += 1
            if not self.stopped("--apply", at):
                self.fail("it never stopped in our program")
            journal = json.loads((self.home / ".local/state/orchestrator-rename/journal.json").read_text()) \
                if (self.home / ".local/state/orchestrator-rename/journal.json").exists() else []
            if any(e.get("what", "").endswith("install claude") and not e.get("done") for e in journal) \
                    and "orchestrator-agent-state" in path.read_text():
                break
            at += 1
            self.renewed()
            self.call("--apply")
            self.runtime_moves_its_folder()
            path = self.home / ".claude/settings.json"
        data = json.loads(path.read_text())
        data["mine"] = 1
        path.write_text(json.dumps(data, indent=2) + "\n")
        said = self.call("--undo")
        self.assertIn("as it was is kept in", said)
        aside = list((self.home / ".local/state/orchestrator-rename/backup").glob("*settings.json.aside*"))
        self.assertEqual(json.loads(aside[0].read_text())["mine"], 1)
        self.assertIn("build-agent-state", path.read_text())


if __name__ == "__main__":
    unittest.main()
