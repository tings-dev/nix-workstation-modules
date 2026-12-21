"""Exercise preparation, replacement and Apply with real Git and fake Nix/root tools.

Each test has a bare remote, a publisher clone standing in for the builder host
(the only writer of flake.lock) and the host's checkout, which only fetches and
fast-forwards. Git runs for real but through a logging wrapper.
"""

import fcntl
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/prepared-system-update.py"
# Loading the helper for tests must not leave bytecode in the checkout.
sys.dont_write_bytecode = True
SPEC = importlib.util.spec_from_file_location("prepared_updates", SCRIPT)
UPDATES = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(UPDATES)

# Git subcommands that only read, fetch into remote-tracking refs, or fast-forward.
READ_OR_FAST_FORWARD = {
    "archive", "cat-file", "config", "fetch", "merge", "merge-base", "rev-parse",
    "status", "symbolic-ref",
}


class PreparedUpdatesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.remote = self.root / "remote.git"
        self.publisher = self.root / "publisher"
        self.repo = self.root / "checkout with spaces"
        self.state = self.root / "state"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "commands.jsonl"
        self.git_env = os.environ | {
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
            "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid",
        }
        self.env = self.git_env | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "UPDATE_TEST_LOG": str(self.log),
            "UPDATE_TEST_ROOT": str(self.root),
            "REAL_GIT": shutil.which("git"),
        }
        self.git("init", "--quiet", "--bare", "-b", "main", self.remote, cwd=self.root)
        self.git("init", "--quiet", "-b", "main", self.publisher, cwd=self.root)
        (self.publisher / "flake.nix").write_text("config\n")
        (self.publisher / "flake.lock").write_text('{"rev": "zero"}\n')
        self.git("add", ".", cwd=self.publisher)
        self.git("commit", "--quiet", "-m", "initial", cwd=self.publisher)
        self.git("remote", "add", "origin", self.remote, cwd=self.publisher)
        self.git("push", "--quiet", "-u", "origin", "main", cwd=self.publisher)
        self.git("clone", "--quiet", self.remote, self.repo, cwd=self.root)
        self.initial = self.git("rev-parse", "HEAD")
        common = '''
import json, os, pathlib, sys
root = pathlib.Path(os.environ["UPDATE_TEST_ROOT"])
with pathlib.Path(os.environ["UPDATE_TEST_LOG"]).open("a") as stream:
    stream.write(json.dumps([pathlib.Path(sys.argv[0]).name, *sys.argv[1:]]) + "\\n")
'''
        self.command("git", common + '''
os.execv(os.environ["REAL_GIT"], ["git", *sys.argv[1:]])
''')
        self.command("nix", common + '''
if sys.argv[1] == "build":
    assert "--no-write-lock-file" in sys.argv
    assert sys.argv[sys.argv.index("--cores") + 1] == "2"
    snapshot = pathlib.Path.cwd()
    (root / "snapshot-config").write_bytes((snapshot / "flake.nix").read_bytes())
    lock = (snapshot / "flake.lock").read_bytes()
    (root / "snapshot-lock").write_bytes(lock)
    if os.environ.get("UPDATE_FAIL") == "build":
        sys.exit(12)
    system = root / ("system-" + json.loads(lock)["rev"])
    (system / "bin").mkdir(parents=True, exist_ok=True)
    (system / "bin/switch-to-configuration").touch()
    pathlib.Path(sys.argv[sys.argv.index("--out-link") + 1]).symlink_to(system)
elif sys.argv[1:3] == ["store", "diff-closures"]:
    assert sys.argv[3] == "/run/current-system"
    assert (pathlib.Path(sys.argv[4]) / "bin/switch-to-configuration").is_file()
    if os.environ.get("UPDATE_FAIL") == "diff":
        sys.exit(14)
    print(os.environ.get("UPDATE_DIFF", "firefox: 144.0 -> 145.0"))
else:
    raise AssertionError(sys.argv)
''')
        self.command("sudo", common + '''
assert sys.argv[1:5] == ["/test/nixos-rebuild", "switch", "--no-reexec", "--store-path"]
assert (pathlib.Path(sys.argv[5]) / "bin/switch-to-configuration").is_file()
if os.environ.get("UPDATE_FAIL") == "apply":
    sys.exit(13)
''')
        for command in ["notify-send", "systemctl"]:
            self.command(command, common)

    def command(self, name, body):
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\n{body}")
        path.chmod(0o700)

    def git(self, *args, cwd=None):
        """The test's own Git, unlogged; it may write freely."""
        return subprocess.run(
            ["git", *map(str, args)], cwd=cwd or self.repo, env=self.git_env,
            check=True, capture_output=True, text=True,
        ).stdout.strip()

    def publish(self, rev):
        """Push a lock commit as the builder host would; return its commit."""
        (self.publisher / "flake.lock").write_text(json.dumps({"rev": rev}) + "\n")
        self.git("commit", "--quiet", "-am", f"chore(nix): update flake inputs to {rev}", cwd=self.publisher)
        self.git("push", "--quiet", "origin", "main", cwd=self.publisher)
        return self.git("rev-parse", "HEAD", cwd=self.publisher)

    def checkout_state(self):
        return {
            "HEAD": self.git("rev-parse", "HEAD"),
            "main": self.git("rev-parse", "refs/heads/main"),
            "index": self.git("ls-files", "--stage"),
            "staged": self.git("diff", "--cached", "--binary"),
            "unstaged": self.git("diff", "--binary"),
            "files": {path.name: path.read_bytes() for path in self.repo.iterdir() if path.is_file()},
        }

    def invoke(self, action, success=True, **environment):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--repository", str(self.repo),
             "--state-dir", str(self.state), "--host", "laptop",
             "--rebuild-command", "/test/nixos-rebuild", action],
            env=self.env | environment, capture_output=True, text=True,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
        return result

    def commands(self, name=None):
        commands = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [entry for entry in commands if name is None or entry[0] == name]

    def assert_never_updates_or_commits(self):
        self.assertFalse([entry for entry in self.commands("nix") if "flake" in entry])
        for entry in self.commands("git"):
            args = entry[1:]
            while args and args[0].startswith("-"):
                args = args[2:] if args[0] in ("-c", "-C") else args[1:]
            self.assertIn(args[0], READ_OR_FAST_FORWARD, entry)
            if args[0] == "merge":
                self.assertIn("--ff-only", args)

    def candidate(self):
        return (self.state / "ready").resolve()

    def metadata(self):
        return json.loads((self.candidate() / "metadata.json").read_text())

    def updates(self):
        return UPDATES.Updates(SimpleNamespace(
            repository=str(self.repo), state_dir=str(self.state), host="laptop",
            rebuild_command="/test/nixos-rebuild", max_jobs="1", cores="2",
        ))

    def test_prepare_builds_fetched_upstream_and_leaves_checkout_untouched(self):
        (self.repo / "flake.nix").write_text("uncommitted config\n")
        (self.repo / "flake.lock").write_text('{"rev": "local"}\n')
        (self.repo / "new.nix").write_text("staged module\n")
        self.git("add", "new.nix")
        (self.repo / "untracked.nix").write_text("untracked\n")
        published = self.publish("one")
        before = self.checkout_state()
        self.invoke("prepare")
        self.assertEqual(self.checkout_state(), before)
        self.assertEqual(self.git("rev-parse", "refs/remotes/origin/main"), published)
        metadata = self.metadata()
        self.assertEqual(metadata["commit"], published)
        self.assertEqual(metadata["upstream"], "origin/main")
        self.assertEqual(metadata["system"], str(self.root / "system-one"))
        self.assertEqual((self.root / "snapshot-lock").read_text(), '{"rev": "one"}\n')
        self.assertEqual((self.root / "snapshot-config").read_text(), "config\n")
        self.assertFalse((self.candidate() / "source/new.nix").exists())
        self.assertFalse((self.candidate() / "source/untracked.nix").exists())
        self.assertEqual(self.commands("sudo"), [])
        self.assert_never_updates_or_commits()

    def test_apply_fast_forwards_and_activates(self):
        published = self.publish("one")
        self.invoke("prepare")
        (self.repo / "untracked.nix").write_text("untracked files do not block\n")
        nix_before = self.commands("nix")
        self.invoke("apply")
        self.assertEqual(self.commands("nix"), nix_before, "Apply must not evaluate, fetch or build")
        self.assertEqual(self.git("rev-parse", "HEAD"), published)
        self.assertEqual(self.git("symbolic-ref", "--short", "HEAD"), "main")
        self.assertEqual((self.repo / "flake.lock").read_text(), '{"rev": "one"}\n')
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=no"), "")
        self.assertEqual((self.repo / "untracked.nix").read_text(), "untracked files do not block\n")
        self.assertEqual(self.commands("sudo")[0][-1], str(self.root / "system-one"))
        self.assertTrue(self.metadata()["applied_at"])
        result = self.invoke("apply", success=False)
        self.assertIn("already applied", result.stderr)
        self.assertEqual(len(self.commands("sudo")), 1)
        self.assert_never_updates_or_commits()

    def test_apply_refuses_uncommitted_tracked_changes(self):
        self.publish("one")
        self.invoke("prepare")

        def stage_new_file():
            (self.repo / "new.nix").write_text("staged module\n")
            self.git("add", "new.nix")

        for name, change in {
            "unstaged": lambda: (self.repo / "flake.nix").write_text("uncommitted config\n"),
            "staged": stage_new_file,
        }.items():
            with self.subTest(change=name):
                change()
                before = self.checkout_state()
                result = self.invoke("apply", success=False)
                self.assertIn("uncommitted changes to tracked files", result.stderr)
                self.assertIn("Commit or stash them", result.stderr)
                self.assertIn("njust switch", result.stderr)
                self.assertEqual(self.checkout_state(), before)
                self.assertEqual(self.commands("sudo"), [])
                self.git("reset", "--hard", "--quiet")
        self.assertNotIn("applied_at", self.metadata())
        self.invoke("apply")
        self.assert_never_updates_or_commits()

    def test_apply_refuses_when_checkout_diverged_or_moved_past_candidate(self):
        self.publish("one")
        self.invoke("prepare")
        (self.repo / "local.nix").write_text("local work\n")
        self.git("add", "local.nix")
        self.git("commit", "--quiet", "-m", "local work")
        status = self.invoke("status")
        self.assertIn("Checkout can fast-forward to it: no.", status.stdout)
        result = self.invoke("apply", success=False)
        self.assertIn("moved since preparation", result.stderr)
        self.assertIn("prepare again", result.stderr)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        self.git("reset", "--hard", "--quiet", self.initial)

        newer = self.publish("two")
        self.git("pull", "--quiet", "--ff-only")
        self.assertEqual(self.git("rev-parse", "HEAD"), newer)
        result = self.invoke("apply", success=False)
        self.assertIn("moved since preparation", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), newer)
        self.assertEqual(self.commands("sudo"), [])
        self.assertNotIn("applied_at", self.metadata())
        self.assert_never_updates_or_commits()

    def test_unchanged_system_suppresses_ready_and_applied_notices(self):
        current = self.root / "current-system"
        current.symlink_to(self.root / "system-zero")
        with patch.object(UPDATES, "CURRENT_SYSTEM", current), patch.dict(os.environ, self.env):
            self.updates().prepare()
            self.assertEqual(self.commands("notify-send"), [])
            self.assertTrue((self.candidate() / "system").is_symlink())
            self.assertEqual(self.metadata()["commit"], self.initial)
            self.updates().apply()
        self.assertEqual(self.commands("notify-send"), [])
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)
        self.assertEqual(len(self.commands("sudo")), 1)

    def test_different_system_notifies_even_without_package_version_changes(self):
        current = self.root / "current-system"
        current.symlink_to(self.root / "system-old")
        with patch.object(UPDATES, "CURRENT_SYSTEM", current), patch.dict(os.environ, self.env | {"UPDATE_DIFF": ""}):
            self.updates().prepare()
        self.assertEqual(len(self.commands("notify-send")), 1)
        self.assertIn("System update ready", self.commands("notify-send")[0])

    def test_failure_still_notifies_when_candidate_matches_running_system(self):
        current = self.root / "current-system"
        current.symlink_to(self.root / "system-zero")
        with patch.object(UPDATES, "CURRENT_SYSTEM", current), patch.dict(os.environ, self.env):
            self.updates().prepare()
            with patch.dict(os.environ, {"UPDATE_FAIL": "build"}):
                with self.assertRaises(subprocess.CalledProcessError):
                    self.updates().prepare()
        self.assertEqual(len(self.commands("notify-send")), 1)
        self.assertIn("System update preparation failed", self.commands("notify-send")[0])

    def test_next_success_replaces_unapplied_candidate_and_old_root(self):
        self.publish("one")
        self.invoke("prepare")
        old = self.candidate()
        newer = self.publish("two")
        self.invoke("prepare")
        new = self.candidate()
        self.assertNotEqual(old, new)
        self.assertFalse(old.exists())
        self.assertEqual(list((self.state / "candidates").iterdir()), [new])
        self.assertEqual((new / "system").resolve(), self.root / "system-two")
        self.assertTrue((new / "system").is_symlink())
        self.invoke("apply")
        self.assertEqual(self.commands("sudo")[0][-1], str(self.root / "system-two"))
        self.assertEqual(self.git("rev-parse", "HEAD"), newer)

    def test_failed_fetch_or_build_keeps_previous_candidate(self):
        self.invoke("prepare")
        old = self.candidate()
        self.publish("one")
        before = self.checkout_state()
        for failure in ["fetch", "build"]:
            with self.subTest(failure=failure):
                environment = {}
                if failure == "fetch":
                    self.git("remote", "set-url", "origin", self.root / "missing.git")
                else:
                    environment["UPDATE_FAIL"] = "build"
                result = self.invoke("prepare", success=False, **environment)
                if failure == "fetch":
                    self.assertIn("Fetching origin/main failed", result.stderr)
                    self.git("remote", "set-url", "origin", self.remote)
                self.assertEqual(self.candidate(), old)
                self.assertEqual(list((self.state / "candidates").iterdir()), [old])
                self.assertEqual(json.loads((self.state / "last-run.json").read_text())["status"], "failed")
                self.assertEqual(self.checkout_state(), before)
                self.assertIn("--urgency=critical", self.commands("notify-send")[-1])
        self.invoke("apply")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)

    def test_branch_without_upstream_is_refused(self):
        self.git("branch", "--unset-upstream")
        result = self.invoke("prepare", success=False)
        self.assertIn("Branch main has no upstream", result.stderr)
        self.assertEqual(self.commands("nix"), [])

    def test_failed_activation_leaves_candidate_unapplied_and_allows_retry(self):
        published = self.publish("one")
        self.invoke("prepare")
        result = self.invoke("apply", success=False, UPDATE_FAIL="apply")
        self.assertIn("Activation failed", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), published)
        self.assertNotIn("applied_at", self.metadata())
        self.invoke("apply")
        self.assertEqual(len(self.commands("sudo")), 2)
        self.assertTrue(self.metadata()["applied_at"])

    def test_lock_excludes_prepare_and_apply(self):
        self.state.mkdir()
        with (self.state / "lock").open("a") as stream:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            for action in ["prepare", "apply"]:
                self.invoke(action, success=False)
        self.assertEqual(self.commands(), [])

    def test_start_is_nonblocking_and_status_handles_no_candidate(self):
        status = self.invoke("status")
        self.assertIn("No prepared update.", status.stdout)
        self.assertEqual(self.commands("nix"), [])
        self.invoke("start")
        self.assertEqual(self.commands("systemctl"), [["systemctl", "--user", "start", "--no-block", "frkl-update-prepare.service"]])

    def test_status_lists_commit_fast_forward_and_changes_without_building(self):
        published = self.publish("one")
        self.invoke("prepare")
        before = self.checkout_state()
        old_commands = self.commands("nix")
        changes = "firefox: 144.0 -> 145.0\nnew-app: ∅ -> 1.0\nold-app: 2.0 -> ∅"
        status = self.invoke("status", UPDATE_DIFF=changes)
        self.assertIn(f"Candidate commit: {published}", status.stdout)
        self.assertIn("Checkout can fast-forward to it: yes", status.stdout)
        self.assertIn("Package changes from the running system:", status.stdout)
        self.assertIn(changes, status.stdout)
        self.assertEqual(self.commands("nix")[len(old_commands):], [
            ["nix", "store", "diff-closures", "/run/current-system", str(self.root / "system-one")],
        ])
        self.assertEqual(self.commands("sudo"), [])
        self.assertEqual(self.checkout_state(), before)
        self.assert_never_updates_or_commits()

    def test_status_reports_no_package_changes(self):
        self.invoke("prepare")
        status = self.invoke("status", UPDATE_DIFF="")
        self.assertIn("No package version or significant store-size changes.", status.stdout)

    def test_status_comparison_failure_does_not_claim_no_changes(self):
        self.invoke("prepare")
        status = self.invoke("status", success=False, UPDATE_FAIL="diff")
        self.assertNotIn("No package version or significant store-size changes.", status.stdout)

    def test_status_compares_applied_candidate_against_current_system(self):
        self.invoke("prepare")
        self.invoke("apply")
        status = self.invoke("status", UPDATE_DIFF="")
        self.assertIn('"applied_at"', status.stdout)
        self.assertNotIn("Checkout can fast-forward", status.stdout)
        self.assertIn("No package version or significant store-size changes.", status.stdout)

    def test_abandoned_work_is_removed_and_tampered_or_old_candidate_refused(self):
        self.invoke("prepare")
        abandoned = self.state / "candidates/candidate-abandoned"
        abandoned.mkdir()
        (abandoned / "partial-build").touch()
        self.invoke("prepare")
        self.assertFalse(abandoned.exists())
        other = self.root / "system-other"
        (other / "bin").mkdir(parents=True)
        (other / "bin/switch-to-configuration").touch()
        link = self.candidate() / "system"
        original = link.resolve()
        link.unlink()
        link.symlink_to(other)
        result = self.invoke("apply", success=False)
        self.assertIn("missing or changed", result.stderr)
        link.unlink()
        link.symlink_to(original)
        metadata = self.metadata()
        metadata["fingerprint"] = "from the lock-writing flow"
        (self.candidate() / "metadata.json").write_text(json.dumps(metadata))
        result = self.invoke("apply", success=False)
        self.assertIn("older version", result.stderr)
        self.assertEqual(self.commands("sudo"), [])


if __name__ == "__main__":
    unittest.main()
