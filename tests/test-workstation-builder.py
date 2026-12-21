"""Exercise the builder job with real Git repositories and fake Nix tools."""

import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/workstation-builder.py"
ACTIVATING = ["nixos-rebuild", "switch-to-configuration", "home-manager"]
ORIGINAL_LOCK = '{"original": true}\n'


class WorkstationBuilderTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.remote = self.root / "remote.git"
        self.state = self.root / "state with spaces"
        self.checkout = self.state / "checkout"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "commands.jsonl"
        home = self.root / "home"
        home.mkdir()
        self.env = os.environ | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "HOME": str(home),
            "GIT_CONFIG_NOSYSTEM": "1",
            "BUILDER_TEST_LOG": str(self.log),
            "BUILDER_TEST_ROOT": str(self.root),
        }
        self.git("init", "--quiet", "--bare", "--initial-branch=main", str(self.remote), cwd=self.root)
        seed = self.root / "seed"
        self.git("clone", "--quiet", str(self.remote), str(seed), cwd=self.root)
        (seed / "flake.nix").write_text("original config\n")
        (seed / "flake.lock").write_text(ORIGINAL_LOCK)
        (seed / ".gitignore").write_text("*.ignored\n")
        self.git("add", ".", cwd=seed)
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "commit", "--quiet", "-m", "initial", cwd=seed)
        self.git("push", "--quiet", "origin", "HEAD:main", cwd=seed)

        common = '''
import json, os, pathlib, subprocess, sys
root = pathlib.Path(os.environ["BUILDER_TEST_ROOT"])
entry = {"argv": [pathlib.Path(sys.argv[0]).name, *sys.argv[1:]], "cwd": os.getcwd()}
def log():
    with pathlib.Path(os.environ["BUILDER_TEST_LOG"]).open("a") as stream:
        stream.write(json.dumps(entry) + "\\n")
'''
        self.command("nix", common + '''
args = sys.argv[1:]
if args[:2] == ["flake", "update"]:
    log()
    if os.environ.get("LOCK_VERSION"):
        pathlib.Path("flake.lock").write_text('{"updated": "' + os.environ["LOCK_VERSION"] + '"}\\n')
elif args == ["eval", "--json", ".#nixosConfigurations", "--apply", "builtins.attrNames"]:
    log()
    print(json.dumps(os.environ.get("HOSTS", "ant gear").split()))
elif args[0] == "build":
    entry["files"] = sorted(os.listdir("."))
    entry["flake.nix"] = pathlib.Path("flake.nix").read_text()
    log()
    prefix, suffix = ".#nixosConfigurations.", ".config.system.build.toplevel"
    assert args[1].startswith(prefix) and args[1].endswith(suffix), args
    assert args[2] == "--out-link" and len(args) == 4, args
    host = args[1][len(prefix):-len(suffix)]
    remote, marker = os.environ.get("ADVANCE_REMOTE"), root / "advanced"
    if remote and not marker.exists():
        marker.touch()
        git = lambda *a: subprocess.run(["git", "--git-dir", remote, *a], check=True,
                                        capture_output=True, text=True).stdout.strip()
        tree = git("rev-parse", "main^{tree}")
        commit = git("-c", "user.name=Other", "-c", "user.email=other@example.invalid",
                     "commit-tree", tree, "-p", "main", "-m", "concurrent")
        git("update-ref", "refs/heads/main", commit)
    if host in os.environ.get("FAIL_HOSTS", "").split():
        sys.exit(1)
    store = root / "store" / (host + "-" + os.environ.get("STORE_VERSION", "one"))
    store.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args[3]).symlink_to(store)
elif args[:2] == ["flake", "check"]:
    log()
    sys.exit(1 if os.environ.get("FAIL_CHECK") else 0)
else:
    log()
    raise AssertionError(args)
''')
        self.command("nix-store", common + '''
log()
args = sys.argv[1:]
assert args[0] == "--add-root" and args[2] == "--realise" and len(args) == 4, args
link, target = pathlib.Path(args[1]), args[3]
assert pathlib.Path(target).is_dir(), target
temporary = link.with_name(link.name + ".tmp")
temporary.unlink(missing_ok=True)
temporary.symlink_to(target)
os.replace(temporary, link)
print(target)
''')
        self.command("custom-update", common + '''
log()
pathlib.Path("flake.lock").write_text('{"custom": true}\\n')
sys.exit(1 if os.environ.get("FAIL_UPDATE") else 0)
''')
        for command in ACTIVATING:
            self.command(command, common + "log()\n")

    def command(self, name, body):
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\n{body}")
        path.chmod(0o700)

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.root, env=self.env,
                              check=True, capture_output=True, text=True).stdout.strip()

    def remote_git(self, *args):
        return self.git("--git-dir", str(self.remote), *args)

    def invoke(self, success=True, extra=(), **environment):
        before = len(self.commands())
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--state-dir", str(self.state),
             "--repository", str(self.remote), "--git-name", "Builder Bot",
             "--git-email", "bot@example.invalid", *extra],
            env=self.env | environment, capture_output=True, text=True,
        )
        if success:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
        for entry in self.commands()[before:]:
            self.assertNotIn(entry["argv"][0], ACTIVATING, "the job must never activate")
            self.assertNotEqual(entry["argv"][:2], ["nix", "profile"])
            if entry["argv"][0] != "nix-store":
                self.assertEqual(entry["cwd"], str(self.checkout), "only the job's own clone is used")
        self.run_commands = self.commands()[before:]
        return result

    def commands(self, name=None):
        entries = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [entry for entry in entries if name is None or entry["argv"][0] == name]

    def ran(self, name, *prefix):
        return [entry["argv"] for entry in self.run_commands
                if entry["argv"][0] == name and entry["argv"][1:1 + len(prefix)] == list(prefix)]

    def built_hosts(self):
        return [argv[2].split(".")[2] for argv in self.ran("nix", "build")]

    def status(self):
        return json.loads((self.state / "status.json").read_text())

    def metrics(self):
        """Samples of metrics.prom: series as written, mapped to its value."""
        lines = (self.state / "metrics.prom").read_text().splitlines()
        return {series: float(value) for series, value in
                (line.rsplit(" ", 1) for line in lines if not line.startswith("#"))}

    def roots(self):
        """Every link below roots/ and where it points."""
        if not (self.state / "roots").exists():
            return {}
        return {str(path.relative_to(self.state / "roots")): os.readlink(path)
                for path in sorted((self.state / "roots").rglob("*")) if path.is_symlink()}

    def store(self, name):
        return str(self.root / "store" / name)

    def test_happy_path_pushes_lock_with_configured_identity_and_publishes_roots(self):
        base = self.remote_git("rev-parse", "main")
        self.invoke(LOCK_VERSION="one")
        head = self.remote_git("rev-parse", "main")
        self.assertNotEqual(head, base)
        self.assertEqual(self.remote_git("rev-parse", "main^"), base)
        self.assertEqual(self.remote_git("log", "-1", "--format=%s|%an <%ae>|%cn <%ce>", "main"),
                         "chore: update flake.lock|Builder Bot <bot@example.invalid>|Builder Bot <bot@example.invalid>")
        self.assertEqual(self.remote_git("diff-tree", "--no-commit-id", "--name-only", "-r", "main"), "flake.lock")
        self.assertEqual(self.remote_git("show", "main:flake.lock"), '{"updated": "one"}')
        self.assertEqual(self.built_hosts(), ["ant", "gear"])
        self.assertEqual(len(self.ran("nix", "flake", "check")), 1)
        self.assertEqual(self.roots(), {"ant/current": self.store("ant-one"),
                                        "gear/current": self.store("gear-one")})
        self.assertEqual(sorted(self.ran("nix-store")), [
            ["nix-store", "--add-root", str(self.state / "roots/ant/current"), "--realise", self.store("ant-one")],
            ["nix-store", "--add-root", str(self.state / "roots/gear/current"), "--realise", self.store("gear-one")],
        ])
        status = self.status()
        self.assertEqual(status["status"], "ok")
        self.assertEqual(status["update"], "ok")
        self.assertEqual(status["base_commit"], base)
        self.assertEqual(status["pushed_commit"], head)
        self.assertEqual(status["hosts"], {"ant": "ok", "gear": "ok"})
        self.assertEqual(status["check"], "ok")
        self.assertIsNone(status["error"])
        self.assertTrue(status["finished_at"].endswith("+00:00"))

    def test_failing_host_builds_the_others_and_publishes_nothing(self):
        self.invoke(LOCK_VERSION="one")
        head, roots = self.remote_git("rev-parse", "main"), self.roots()
        result = self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_HOSTS="ant")
        self.assertIn("ant", result.stderr)
        self.assertEqual(self.built_hosts(), ["ant", "gear"])
        self.assertEqual(self.remote_git("rev-parse", "main"), head)
        self.assertEqual(self.roots(), roots)
        self.assertEqual(self.ran("nix-store"), [])
        status = self.status()
        self.assertEqual(status["status"], "failed")
        self.assertEqual(status["hosts"], {"ant": "failed", "gear": "ok"})
        self.assertIsNone(status["pushed_commit"])
        self.assertIn("ant", status["error"])

    def test_failing_flake_check_publishes_nothing(self):
        head = self.remote_git("rev-parse", "main")
        result = self.invoke(success=False, LOCK_VERSION="one", FAIL_CHECK="1")
        self.assertIn("nix flake check", result.stderr)
        self.assertEqual(self.remote_git("rev-parse", "main"), head)
        self.assertEqual(self.roots(), {})
        self.assertEqual(self.status()["check"], "failed")
        self.assertEqual(self.status()["status"], "failed")

    def test_unchanged_lock_is_success_without_commit(self):
        head = self.remote_git("rev-parse", "main")
        self.invoke()
        self.assertEqual(self.remote_git("rev-parse", "main"), head)
        self.assertEqual(self.roots(), {"ant/current": self.store("ant-one"),
                                        "gear/current": self.store("gear-one")})
        self.assertIsNone(self.status()["pushed_commit"])
        self.assertEqual(self.status()["status"], "ok")

    def test_roots_keep_the_last_two_published_builds(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(LOCK_VERSION="two", STORE_VERSION="two")
        self.assertEqual(self.roots(), {
            "ant/current": self.store("ant-two"), "ant/previous": self.store("ant-one"),
            "gear/current": self.store("gear-two"), "gear/previous": self.store("gear-one"),
        })
        self.invoke(LOCK_VERSION="three", STORE_VERSION="three")
        expected = {
            "ant/current": self.store("ant-three"), "ant/previous": self.store("ant-two"),
            "gear/current": self.store("gear-three"), "gear/previous": self.store("gear-two"),
        }
        self.assertEqual(self.roots(), expected)
        self.invoke(LOCK_VERSION="three", STORE_VERSION="three")
        self.assertEqual(self.roots(), expected)
        self.assertEqual(self.ran("nix-store"), [], "an unchanged build must not touch its roots")

    def test_stray_commit_and_files_in_clone_are_discarded(self):
        self.invoke(LOCK_VERSION="one")
        published = self.remote_git("rev-parse", "main")
        (self.checkout / "flake.nix").write_text("stray config\n")
        self.git("-c", "user.name=Stray", "-c", "user.email=stray@example.invalid",
                 "commit", "--quiet", "-am", "stray", cwd=self.checkout)
        stray = self.git("rev-parse", "HEAD", cwd=self.checkout)
        (self.checkout / "stray.txt").write_text("untracked\n")
        (self.checkout / "junk.ignored").write_text("ignored\n")
        self.invoke(LOCK_VERSION="two")
        for entry in (entry for entry in self.run_commands if entry["argv"][:2] == ["nix", "build"]):
            self.assertEqual(entry["flake.nix"], "original config\n")
            self.assertNotIn("stray.txt", entry["files"])
            self.assertNotIn("junk.ignored", entry["files"])
        head = self.remote_git("rev-parse", "main")
        self.assertEqual(self.remote_git("rev-parse", "main^"), published)
        self.assertEqual(self.remote_git("show", "main:flake.nix"), "original config")
        self.assertNotEqual(head, stray)
        self.assertEqual(self.git("rev-parse", "HEAD", cwd=self.checkout), head)
        self.assertFalse((self.checkout / "stray.txt").exists())
        self.assertFalse((self.checkout / "junk.ignored").exists())
        self.assertEqual((self.checkout / "flake.nix").read_text(), "original config\n")

    def test_remote_moving_during_the_run_rejects_the_push(self):
        self.invoke(LOCK_VERSION="one")
        roots = self.roots()
        result = self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two",
                             ADVANCE_REMOTE=str(self.remote))
        self.assertIn("Pushing", result.stderr)
        self.assertEqual(self.remote_git("log", "-1", "--format=%s", "main"), "concurrent")
        self.assertEqual(self.remote_git("show", "main:flake.lock"), '{"updated": "one"}')
        self.assertEqual(self.roots(), roots)
        self.assertEqual(self.ran("nix-store"), [])
        status = self.status()
        self.assertEqual(status["status"], "failed")
        self.assertIsNone(status["pushed_commit"])
        self.assertEqual(status["hosts"], {"ant": "ok", "gear": "ok"})

    def test_removed_host_loses_its_roots(self):
        self.invoke(LOCK_VERSION="one")
        self.assertIn("gear/current", self.roots())
        self.invoke(LOCK_VERSION="two", HOSTS="ant")
        self.assertEqual(self.roots(), {"ant/current": self.store("ant-one")})
        self.assertFalse((self.state / "roots/gear").exists())
        self.assertFalse((self.state / "candidates/gear").is_symlink())

    def test_custom_update_command_replaces_nix_flake_update(self):
        command = ["--update-command", "custom-update --nested-first 'two words'"]
        head = self.remote_git("rev-parse", "main")
        self.invoke(extra=command, LOCK_VERSION="ignored")
        self.assertEqual(self.ran("custom-update"), [["custom-update", "--nested-first", "two words"]])
        self.assertEqual(self.ran("nix", "flake", "update"), [])
        self.assertEqual(self.remote_git("show", "main:flake.lock"), '{"custom": true}')
        published, roots = self.remote_git("rev-parse", "main"), self.roots()
        self.assertNotEqual(published, head)

        self.invoke(success=False, extra=command, FAIL_UPDATE="1", STORE_VERSION="two")
        self.assertEqual(self.remote_git("rev-parse", "main"), published)
        self.assertEqual(self.roots(), roots)
        self.assertEqual(self.ran("nix", "build"), [])
        status = self.status()
        self.assertEqual(status["update"], "failed")
        self.assertEqual(status["status"], "failed")
        self.assertIsNone(status["pushed_commit"])

    def test_metrics_report_each_host_and_the_published_commit(self):
        self.invoke(LOCK_VERSION="one")
        head = self.remote_git("rev-parse", "main")
        metrics = self.metrics()
        self.assertEqual(metrics["workstation_builder_run_success"], 1)
        self.assertEqual(metrics['workstation_builder_host_build_success{built_host="ant"}'], 1)
        self.assertEqual(metrics['workstation_builder_host_build_success{built_host="gear"}'], 1)
        self.assertEqual(metrics[f'workstation_builder_published_info{{revision="{head}"}}'], 1)
        finished = metrics["workstation_builder_last_run_timestamp_seconds"]
        self.assertGreater(finished, 1_700_000_000)
        self.assertEqual(metrics["workstation_builder_last_success_timestamp_seconds"], finished)
        self.assertEqual(metrics['workstation_builder_host_last_success_timestamp_seconds{built_host="ant"}'], finished)
        self.assertEqual((self.state / "metrics.prom").stat().st_mode & 0o777, 0o644)
        text = (self.state / "metrics.prom").read_text()
        self.assertIn("# TYPE workstation_builder_host_build_success gauge\n", text)
        self.assertTrue(text.endswith("\n"))

    def test_metrics_keep_the_last_success_through_a_failed_run(self):
        self.invoke(LOCK_VERSION="one")
        published = self.remote_git("rev-parse", "main")
        first = self.metrics()
        success = self.status()["last_success"]
        self.invoke(success=False, LOCK_VERSION="two", FAIL_HOSTS="ant")
        metrics = self.metrics()
        self.assertEqual(metrics["workstation_builder_run_success"], 0)
        self.assertEqual(metrics['workstation_builder_host_build_success{built_host="ant"}'], 0)
        self.assertEqual(metrics['workstation_builder_host_build_success{built_host="gear"}'], 1)
        self.assertEqual(metrics["workstation_builder_last_success_timestamp_seconds"],
                         first["workstation_builder_last_success_timestamp_seconds"])
        self.assertEqual(metrics['workstation_builder_host_last_success_timestamp_seconds{built_host="ant"}'],
                         first['workstation_builder_host_last_success_timestamp_seconds{built_host="ant"}'])
        self.assertEqual(metrics[f'workstation_builder_published_info{{revision="{published}"}}'], 1)
        after = self.status()["last_success"]
        self.assertEqual(after["finished_at"], success["finished_at"])
        self.assertEqual(after["commit"], published)
        self.assertEqual(after["hosts"]["ant"], success["hosts"]["ant"])

    def test_metrics_of_a_run_that_never_succeeded_have_no_success_time(self):
        self.invoke(success=False, LOCK_VERSION="one", FAIL_HOSTS="ant gear")
        metrics = self.metrics()
        self.assertEqual(metrics["workstation_builder_run_success"], 0)
        self.assertNotIn("workstation_builder_last_success_timestamp_seconds", metrics)
        self.assertFalse([series for series in metrics if series.startswith("workstation_builder_published_info")])
        self.assertFalse([series for series in metrics if "host_last_success" in series])

    def test_durations_cover_the_run_its_steps_and_each_attempted_host(self):
        self.invoke(success=False, LOCK_VERSION="one", FAIL_HOSTS="ant")
        durations = self.status()["durations"]
        self.assertEqual(sorted(durations), ["check", "hosts", "run", "update"])
        self.assertEqual(sorted(durations["hosts"]), ["ant", "gear"])
        for value in [durations["run"], durations["update"], durations["check"], *durations["hosts"].values()]:
            self.assertIsInstance(value, float)
            self.assertGreaterEqual(value, 0)
        self.assertGreaterEqual(durations["run"], durations["update"] + durations["check"] + sum(durations["hosts"].values()))
        metrics = self.metrics()
        self.assertEqual(metrics["workstation_builder_run_duration_seconds"], durations["run"])
        self.assertEqual(metrics['workstation_builder_step_duration_seconds{step="update"}'], durations["update"])
        self.assertEqual(metrics['workstation_builder_step_duration_seconds{step="check"}'], durations["check"])
        self.assertEqual(metrics['workstation_builder_host_build_duration_seconds{built_host="ant"}'], durations["hosts"]["ant"])
        self.assertEqual(metrics['workstation_builder_host_build_duration_seconds{built_host="gear"}'], durations["hosts"]["gear"])

    def test_durations_leave_out_the_steps_a_run_never_reached(self):
        self.invoke(success=False, extra=["--update-command", "custom-update"], FAIL_UPDATE="1")
        durations = self.status()["durations"]
        self.assertIsNone(durations["check"])
        self.assertEqual(durations["hosts"], {})
        self.assertGreaterEqual(durations["run"], durations["update"])
        metrics = self.metrics()
        self.assertIn("workstation_builder_run_duration_seconds", metrics)
        self.assertIn('workstation_builder_step_duration_seconds{step="update"}', metrics)
        self.assertNotIn('workstation_builder_step_duration_seconds{step="check"}', metrics)
        self.assertFalse([series for series in metrics if "host_build_duration" in series])

    def test_unchanged_lock_reports_the_built_commit_as_published(self):
        base = self.remote_git("rev-parse", "main")
        self.invoke()
        self.assertEqual(self.metrics()[f'workstation_builder_published_info{{revision="{base}"}}'], 1)

    def test_removed_host_leaves_the_metrics(self):
        self.invoke(LOCK_VERSION="one")
        self.invoke(LOCK_VERSION="two", HOSTS="gear")
        self.assertFalse([series for series in self.metrics() if 'built_host="ant"' in series])
        self.assertEqual(list(self.status()["last_success"]["hosts"]), ["gear"])

    def test_flake_without_hosts_fails(self):
        self.invoke(success=False, HOSTS="")
        self.assertEqual(self.ran("nix", "build"), [])
        self.assertEqual(self.status()["status"], "failed")

    def test_concurrent_run_is_refused(self):
        self.state.mkdir()
        with (self.state / "lock").open("a") as stream:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = self.invoke(success=False)
        self.assertIn("Another run", result.stderr)
        self.assertEqual(self.commands(), [])
        self.assertFalse((self.state / "status.json").exists())
        self.assertFalse(self.checkout.exists())


if __name__ == "__main__":
    unittest.main()
