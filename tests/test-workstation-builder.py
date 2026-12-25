"""Exercise the builder job with real Git repositories and fake Nix tools."""

import fcntl
import importlib.util
import json
import os
from pathlib import Path
import shlex
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/workstation-builder.py"
CLOSING_STEPS = SCRIPT.with_name("return-store-space.sh")
ACTIVATION = SCRIPT.with_name("activate-built-system.sh")
ACTIVATING = ["nixos-rebuild", "switch-to-configuration", "home-manager"]
ORIGINAL_LOCK = '{"original": true}\n'
MIB = 1024 * 1024
UPSTREAM_KEYS = "cache.example.org-1:a2V5 mirror.example.net-1:a2V5"
# What the systems consist of. By default every host has a package, none of its
# derivation's attributes is set and no cache signed it. Paths get the run's
# STORE_VERSION as a suffix. A build-time package is not in the built system.
PACKAGES = {
    "editor-source": {"mib": 900, "ca": "fixed:sha256:x", "build_time": True},
    "generator": {"mib": 11, "build_time": True},
    "library": {"mib": 50, "signatures": ["cache.example.org-1:c2ln"]},
    "editor": {"mib": 400, "references": ["library"]},
    "browser": {"mib": 300, "signatures": ["mirror.example.net-1:c2ln"]},
    "browser-wrapper": {"mib": 1, "references": ["browser"]},
    "chat": {"mib": 30, "hosts": ["ant"]},
    "flake-source": {"mib": 60, "deriver": False},
    "units": {"mib": 20, "env": {"allowSubstitutes": ""}},
    "system-path": {"mib": 200, "structuredAttrs": {"allowSubstitutes": False},
                    "references": ["editor", "browser-wrapper"]},
}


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
        self.current_system = self.root / "current-system"
        home = self.root / "home"
        home.mkdir()
        self.env = os.environ | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "HOME": str(home),
            "GIT_CONFIG_NOSYSTEM": "1",
            "BUILDER_TEST_LOG": str(self.log),
            "BUILDER_TEST_ROOT": str(self.root),
            "TRUSTED_KEYS": UPSTREAM_KEYS,
        }
        (self.root / "packages.json").write_text(json.dumps(PACKAGES))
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
store, database = root / "store", root / "store.json"
version = os.environ.get("STORE_VERSION", "one")
def valid():
    return json.loads(database.read_text()) if database.exists() else {}
def register(paths):
    database.write_text(json.dumps(valid() | paths))
def closure(paths, known):
    seen, queue = set(), list(paths)
    while queue:
        path = queue.pop()
        if path not in seen:
            seen.add(path)
            queue.extend(known[path]["references"])
    return seen
def packages(host):
    """Everything the host's system needs, dependencies first, itself last."""
    found = {name: package for name, package in json.loads((root / "packages.json").read_text()).items()
             if host in package.get("hosts", [host])}
    return found | {host: {"mib": 20, "env": {"allowSubstitutes": ""}, "references": [
        name for name, package in found.items() if not package.get("build_time")]}}
def path_of(name):
    return str(store / f"{name}-{version}")
def instantiate(host):
    """Write the derivations of the host's system, as evaluating it does."""
    store.mkdir(exist_ok=True)
    wanted = packages(host)
    for name, package in wanted.items():
        pathlib.Path(path_of(name) + ".drv").write_text(json.dumps(
            {key: package[key] for key in ("env", "structuredAttrs") if key in package} | {"name": name}))
    return path_of(host) + ".drv", wanted
def host_of(attribute):
    prefix, suffix = ".#nixosConfigurations.", ".config.system.build.toplevel"
    assert attribute.startswith(prefix) and attribute.endswith(suffix), attribute
    return attribute[len(prefix):-len(suffix)]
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
    assert args[2] == "--out-link" and len(args) == 4, args
    host = host_of(args[1])
    entry["built"] = []
    remote, marker = os.environ.get("ADVANCE_REMOTE"), root / "advanced"
    if remote and not marker.exists():
        marker.touch()
        git = lambda *a: subprocess.run(["git", "--git-dir", remote, *a], check=True,
                                        capture_output=True, text=True).stdout.strip()
        tree = git("rev-parse", "main^{tree}")
        commit = git("-c", "user.name=Other", "-c", "user.email=other@example.invalid",
                     "commit-tree", tree, "-p", "main", "-m", "concurrent")
        git("update-ref", "refs/heads/main", commit)
    failing = [*os.environ.get("FAIL_HOSTS", "").split(), *os.environ.get("FAIL_PACKAGES", "").split()]
    _, wanted = instantiate(host)
    for name, package in wanted.items():
        path = path_of(name)
        if name in failing:
            log()
            sys.exit(1)
        if path in valid():
            continue
        pathlib.Path(path).mkdir()
        register({path: {
            "narSize": package["mib"] * 1024 * 1024, "signatures": package.get("signatures", []),
            "deriver": path + ".drv" if package.get("deriver", True) else None, "ca": package.get("ca"),
            "references": [path, *map(path_of, package.get("references", []))]}})
        entry["built"].append(name)
    log()
    pathlib.Path(args[3]).symlink_to(path_of(host))
elif args[:2] == ["flake", "check"]:
    log()
    sys.exit(1 if os.environ.get("FAIL_CHECK") else 0)
elif args == ["config", "show", "trusted-public-keys"]:
    log()
    print(os.environ["TRUSTED_KEYS"])
elif args[:4] == ["path-info", "--json", "--json-format", "1"]:
    assert args[-1] == "--stdin" and args[4:-1] in ([], ["--recursive"]), args
    log()
    if os.environ.get("FAIL_PATH_INFO"):
        sys.exit(1)
    known, paths = valid(), sys.stdin.read().split()
    if "--recursive" in args:
        paths = closure(paths, known)
    print(json.dumps({path: known.get(path) for path in paths}))
elif args[:2] == ["path-info", "--derivation"]:
    log()
    host, = map(host_of, args[2:])
    if host in os.environ.get("FAIL_EVALUATION", "").split():
        sys.exit(1)
    print(instantiate(host)[0])
elif args == ["derivation", "show", "--stdin"]:
    log()
    shown = {}
    for path in map(pathlib.Path, sys.stdin.read().split()):
        if not path.exists():
            sys.exit(f"error: path '{path}' is not a valid store path")
        shown[path.name] = {"env": {}} | json.loads(path.read_text())
    print(json.dumps({"derivations": shown, "version": 4}))
else:
    log()
    raise AssertionError(args)
''')
        self.command("nix-store", common + '''
args = sys.argv[1:]
if args[:3] == ["--query", "--requisites", "--include-outputs"]:
    log()
    derivation, = map(pathlib.Path, args[3:])
    assert derivation.exists(), derivation
    known = valid()
    paths = [path_of(name) for name in packages(json.loads(derivation.read_text())["name"])]
    print("\\n".join([*(path + ".drv" for path in paths),
                     *sorted(closure([path for path in paths if path in known], known))]))
    sys.exit()
roots = pathlib.Path(args[1]).parents[1]
entry["roots"] = sorted(str(path.relative_to(roots)) for path in roots.rglob("*") if path.is_symlink())
log()
assert args[0] == "--add-root" and args[2] == "--realise" and len(args) == 4, args
link, target = pathlib.Path(args[1]), args[3]
assert target in valid(), target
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
        self.command("nixos-rebuild", common + '''
state = root / "state with spaces"
for name in ("roots", "candidates"):
    entry[name] = sorted(str(path.relative_to(state / name))
                         for path in (state / name).rglob("*") if path.is_symlink())
entry["published"] = subprocess.run(["git", "--git-dir", root / "remote.git", "show", "main:flake.lock"],
                                    check=True, capture_output=True, text=True).stdout
log()
assert sys.argv[1:-1] == ["switch", "--no-reexec", "--store-path"], sys.argv
assert sys.argv[-1] in valid(), sys.argv
if os.environ.get("FAIL_ACTIVATION"):
    sys.exit(4)
current = root / "current-system"
current.unlink(missing_ok=True)
current.symlink_to(sys.argv[-1])
''')

    def command(self, name, body):
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\n{body}")
        path.chmod(0o700)

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.root, env=self.env,
                              check=True, capture_output=True, text=True).stdout.strip()

    def remote_git(self, *args):
        return self.git("--git-dir", str(self.remote), *args)

    def self_activation(self, host="ant"):
        """Options that turn self-activation on, as the builder feature does.

        Its root unit is left out: the job runs what that unit runs.
        """
        command = ["bash", ACTIVATION, self.state / "candidates" / host, "nixos-rebuild"]
        return ["--host", host, "--current-system", str(self.current_system),
                "--activation-command", shlex.join(map(str, command))]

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
            if "--activation-command" not in extra:
                self.assertNotIn(entry["argv"][0], ACTIVATING, "the job must not activate unasked")
            self.assertNotEqual(entry["argv"][:2], ["nix", "profile"])
            store_query = entry["argv"][1:2] in (["path-info"], ["derivation"], ["config"]) and ".#" not in " ".join(entry["argv"])
            if entry["argv"][0] != "nix-store" and not store_query:
                self.assertEqual(entry["cwd"], str(self.checkout), "only the job's own clone is used")
        self.run_commands = self.commands()[before:]
        self.assertEqual(self.links("candidates"), {}, "no candidate survives the end of a run")
        return result

    def commands(self, name=None):
        entries = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [entry for entry in entries if name is None or entry["argv"][0] == name]

    def ran(self, name, *prefix):
        return [entry["argv"] for entry in self.run_commands
                if entry["argv"][0] == name and entry["argv"][1:1 + len(prefix)] == list(prefix)]

    def built_hosts(self):
        return [argv[2].split(".")[2] for argv in self.ran("nix", "build")]

    def built_packages(self):
        return [name for entry in self.run_commands for name in entry.get("built", [])]

    def added_roots(self):
        return self.ran("nix-store", "--add-root")

    def collect_garbage(self):
        """Delete what no link of the job reaches; derivers of the rest stay."""
        database = self.root / "store.json"
        known = json.loads(database.read_text())
        live, queue = set(), [*self.links("roots").values(), *self.links("candidates").values()]
        while queue:
            path = queue.pop()
            if path not in live:
                live.add(path)
                queue.extend(known[path]["references"])
        for path in known.keys() - live:
            Path(path).rmdir()
            Path(path + ".drv").unlink(missing_ok=True)
        database.write_text(json.dumps({path: known[path] for path in live}))

    def status(self):
        return json.loads((self.state / "status.json").read_text())

    def metrics(self):
        """Samples of metrics.prom: series as written, mapped to its value."""
        lines = (self.state / "metrics.prom").read_text().splitlines()
        return {series: float(value) for series, value in
                (line.rsplit(" ", 1) for line in lines if not line.startswith("#"))}

    def links(self, name):
        """Every link below a directory of the state and where it points."""
        directory = self.state / name
        return {str(path.relative_to(directory)): os.readlink(path)
                for path in sorted(directory.rglob("*")) if path.is_symlink()}

    def roots(self):
        return self.links("roots")

    def store(self, name):
        return str(self.root / "store" / name)

    def rooted(self, **sets):
        """The links expected below roots/ for these store paths of each set."""
        return {f"{kept}/{name}": self.store(name) for kept, names in sets.items() for name in names.split()}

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
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one"))
        self.assertEqual(sorted(self.ran("nix-store")), [
            ["nix-store", "--add-root", str(self.state / "roots/published" / name), "--realise", self.store(name)]
            for name in ("chat-one", "editor-one")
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
        head = self.remote_git("rev-parse", "main")
        result = self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_HOSTS="ant")
        self.assertIn("ant", result.stderr)
        self.assertEqual(self.built_hosts(), ["ant", "gear"])
        self.assertEqual(self.remote_git("rev-parse", "main"), head)
        self.assertEqual({link: path for link, path in self.roots().items() if link.startswith("published/")},
                         self.rooted(published="chat-one editor-one"))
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
        self.assertEqual(self.roots(), self.rooted(failed="chat-one editor-one generator-one"))
        self.assertEqual(self.status()["check"], "failed")
        self.assertEqual(self.status()["status"], "failed")

    def test_unchanged_lock_is_success_without_commit(self):
        head = self.remote_git("rev-parse", "main")
        self.invoke()
        self.assertEqual(self.remote_git("rev-parse", "main"), head)
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one"))
        self.assertIsNone(self.status()["pushed_commit"])
        self.assertEqual(self.status()["status"], "ok")

    def test_roots_are_the_costly_builder_only_packages_of_the_latest_published_generation(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(LOCK_VERSION="two", STORE_VERSION="two")
        expected = self.rooted(published="chat-two editor-two")
        self.assertEqual(self.roots(), expected)
        self.invoke(LOCK_VERSION="two", STORE_VERSION="two")
        self.assertEqual(self.roots(), expected)
        self.assertEqual(self.added_roots(), [], "an unchanged build must not touch its roots")
        self.collect_garbage()
        self.assertEqual(sorted(path.name for path in (self.root / "store").iterdir() if path.is_dir()),
                         ["chat-two", "editor-two", "library-two"])

    def test_new_roots_exist_before_old_ones_are_removed(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_CHECK="1")
        old = self.rooted(published="chat-one editor-one", failed="chat-two editor-two generator-two")
        self.assertEqual(self.roots(), old)
        self.invoke(LOCK_VERSION="three", STORE_VERSION="three")
        additions = [entry for entry in self.run_commands if "roots" in entry]
        self.assertEqual(len(additions), 2)
        for entry in additions:
            self.assertLessEqual(set(old), set(entry["roots"]))
        self.assertEqual(self.roots(), self.rooted(published="chat-three editor-three"))

    def test_threshold_decides_what_is_costly(self):
        self.invoke(extra=["--keep-threshold-mib", "31"], LOCK_VERSION="one")
        self.assertEqual(self.roots(), self.rooted(published="editor-one"))
        self.invoke(extra=["--keep-threshold-mib", "1"], LOCK_VERSION="two")
        self.assertEqual(self.roots(), self.rooted(published="browser-wrapper-one chat-one editor-one"))

    def test_upstream_caches_are_the_ones_the_host_trusts(self):
        self.invoke(LOCK_VERSION="one", TRUSTED_KEYS="cache.example.org-1:a2V5")
        self.assertEqual(self.roots(), self.rooted(published="browser-one chat-one editor-one"))

    def test_failed_run_keeps_the_builder_only_packages_it_built_for_the_retry(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_PACKAGES="browser-wrapper")
        self.assertEqual(self.status()["hosts"], {"ant": "failed", "gear": "failed"})
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one", failed="editor-two generator-two"))

        self.collect_garbage()
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_HOSTS="ant gear")
        self.assertNotIn("editor", self.built_packages())
        self.assertNotIn("generator", self.built_packages())
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one",
                                                   failed="chat-two editor-two generator-two"))

        self.collect_garbage()
        self.invoke(success=False, LOCK_VERSION="three", STORE_VERSION="three", FAIL_HOSTS="ant")
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one",
                                                   failed="chat-three editor-three generator-three"))

        self.collect_garbage()
        self.invoke(LOCK_VERSION="three", STORE_VERSION="three")
        self.assertFalse({"chat", "editor", "generator"} & set(self.built_packages()))
        self.assertEqual(self.roots(), self.rooted(published="chat-three editor-three"))

    def test_failed_run_adds_only_what_is_not_published_already(self):
        self.invoke(LOCK_VERSION="one")
        self.invoke(success=False, LOCK_VERSION="two", FAIL_CHECK="1")
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one", failed="generator-one"))

    def test_host_that_does_not_evaluate_leaves_the_packages_of_the_others(self):
        self.invoke(success=False, LOCK_VERSION="one", FAIL_HOSTS="ant", FAIL_EVALUATION="ant")
        self.assertEqual(self.roots(), self.rooted(failed="editor-one generator-one"))
        self.assertIn("ant", self.status()["error"])

    def test_run_that_builds_nothing_leaves_the_packages_of_the_failed_one(self):
        self.invoke(success=False, LOCK_VERSION="one", FAIL_CHECK="1")
        self.invoke(success=False, extra=["--update-command", "custom-update"], FAIL_UPDATE="1")
        self.assertEqual(self.roots(), self.rooted(failed="chat-one editor-one generator-one"))

    def test_failure_to_select_packages_keeps_the_old_ones_and_fails_the_run(self):
        self.invoke(LOCK_VERSION="one")
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_PATH_INFO="1")
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one"))
        self.assertEqual(self.status()["status"], "failed")
        self.assertEqual(self.status()["pushed_commit"], self.remote_git("rev-parse", "main"))
        self.assertNotIn("workstation_builder_kept_size_bytes", self.metrics())

    def whole_system_roots(self):
        """Leave the state as the job did when it rooted whole systems."""
        for version in ("one", "two"):
            self.invoke(LOCK_VERSION=version, STORE_VERSION=version)
        for link in (self.state / "roots/published").iterdir():
            link.unlink()
        (self.state / "roots/published").rmdir()
        for host in ("ant", "gear"):
            directory = self.state / "roots" / host
            directory.mkdir()
            (directory / "current").symlink_to(self.store(f"{host}-two"))
            (directory / "previous").symlink_to(self.store(f"{host}-one"))
            candidate = self.state / "candidates" / host
            candidate.parent.mkdir(exist_ok=True)
            candidate.symlink_to(self.store(f"{host}-two"))

    def test_first_run_removes_the_whole_system_roots(self):
        self.whole_system_roots()
        self.invoke(LOCK_VERSION="three", STORE_VERSION="three")
        self.assertEqual(self.roots(), self.rooted(published="chat-three editor-three"))
        self.assertEqual([path.name for path in (self.state / "roots").iterdir()], ["published"])

    def test_first_run_that_fails_still_keeps_the_published_packages(self):
        self.whole_system_roots()
        self.invoke(success=False, extra=["--update-command", "custom-update"], FAIL_UPDATE="1")
        self.assertEqual(self.roots(), self.rooted(published="chat-two editor-two"))
        self.assertEqual([path.name for path in (self.state / "roots").iterdir()], ["published"])
        for entry in self.run_commands:
            if "roots" in entry:
                self.assertLessEqual({"ant/current", "gear/current"}, set(entry["roots"]))

    def test_metrics_report_the_size_of_the_kept_packages_with_their_dependencies(self):
        self.invoke(LOCK_VERSION="one")
        size = (400 + 50 + 30) * MIB
        self.assertEqual(self.metrics()["workstation_builder_kept_size_bytes"], size)
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_HOSTS="ant")
        self.assertEqual(self.metrics()["workstation_builder_kept_size_bytes"], size)

    def activations(self):
        """The systems this run activated."""
        return [argv[-1] for argv in self.ran("nixos-rebuild")]

    def test_self_activation_switches_to_the_built_system_of_the_own_host(self):
        self.invoke(extra=self.self_activation("gear"), LOCK_VERSION="one")
        self.assertEqual(self.ran("nixos-rebuild"), [
            ["nixos-rebuild", "switch", "--no-reexec", "--store-path", self.store("gear-one")]])
        self.assertEqual(self.built_hosts(), ["ant", "gear"], "nothing is built again")
        self.assertEqual(self.status()["status"], "ok")
        self.assertEqual(self.status()["activation"], "ok")
        self.assertIsNone(self.status()["error"])
        self.assertEqual(self.metrics()["workstation_builder_run_success"], 1)
        self.assertEqual(self.metrics()["workstation_builder_activation_success"], 1)

    def test_self_activation_follows_the_publish_and_precedes_the_release(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(extra=self.self_activation(), LOCK_VERSION="two", STORE_VERSION="two")
        activation, = [entry for entry in self.run_commands if entry["argv"][0] == "nixos-rebuild"]
        self.assertEqual(activation["published"], '{"updated": "two"}\n')
        self.assertEqual(activation["candidates"], ["ant", "gear"])
        # Whatever the switch does to this job, the published packages are safe.
        self.assertEqual(activation["roots"], ["published/chat-two", "published/editor-two"])

    def test_self_activation_does_not_need_a_changed_lock(self):
        self.invoke(extra=self.self_activation())
        self.assertIsNone(self.status()["pushed_commit"])
        self.assertEqual(self.activations(), [self.store("ant-one")])

    def test_running_system_is_not_activated_again(self):
        self.invoke(extra=self.self_activation(), LOCK_VERSION="one")
        self.assertEqual(self.activations(), [self.store("ant-one")])
        self.invoke(extra=self.self_activation(), LOCK_VERSION="two")
        self.assertEqual(self.activations(), [])
        self.assertEqual(self.status()["status"], "ok")
        self.assertIsNone(self.status()["activation"])
        self.assertNotIn("workstation_builder_activation_success", self.metrics())
        self.invoke(extra=self.self_activation(), LOCK_VERSION="three", STORE_VERSION="three")
        self.assertEqual(self.activations(), [self.store("ant-three")])

    def test_run_that_does_not_publish_does_not_activate(self):
        for failure in ({"FAIL_HOSTS": "gear"}, {"FAIL_CHECK": "1"}, {"ADVANCE_REMOTE": str(self.remote)}):
            with self.subTest(failure):
                self.invoke(success=False, extra=self.self_activation(), LOCK_VERSION="one", **failure)
                self.assertEqual(self.activations(), [])
                self.assertIsNone(self.status()["activation"])
                self.assertNotIn("activat", self.status()["error"].lower())

    def test_without_self_activation_nothing_is_activated(self):
        self.invoke(LOCK_VERSION="one")
        self.assertEqual([entry for entry in self.run_commands if entry["argv"][0] in ACTIVATING], [])
        self.assertIsNone(self.status()["activation"])
        self.assertNotIn("workstation_builder_activation_success", self.metrics())

    def test_failed_activation_fails_the_run_and_leaves_it_published(self):
        self.invoke(LOCK_VERSION="one", STORE_VERSION="one")
        self.invoke(success=False, LOCK_VERSION="two", STORE_VERSION="two", FAIL_CHECK="1")
        result = self.invoke(success=False, extra=self.self_activation(),
                             LOCK_VERSION="three", STORE_VERSION="three", FAIL_ACTIVATION="1")
        self.assertIn("Activation", result.stderr)
        self.assertEqual(self.remote_git("show", "main:flake.lock"), '{"updated": "three"}')
        status = self.status()
        self.assertEqual(status["status"], "failed")
        self.assertEqual(status["activation"], "failed")
        self.assertIn("Activation", status["error"])
        self.assertIn(self.store("ant-three"), status["error"])
        self.assertEqual(status["pushed_commit"], self.remote_git("rev-parse", "main"))
        self.assertEqual(status["hosts"], {"ant": "ok", "gear": "ok"})
        self.assertEqual(self.metrics()["workstation_builder_run_success"], 0)
        self.assertEqual(self.metrics()["workstation_builder_activation_success"], 0)
        # As after a successful run: there is nothing to build again.
        self.assertEqual(self.roots(), self.rooted(published="chat-three editor-three"))

    def test_failed_activation_is_tried_again_by_the_next_run(self):
        self.invoke(success=False, extra=self.self_activation(), LOCK_VERSION="one", FAIL_ACTIVATION="1")
        self.invoke(extra=self.self_activation(), LOCK_VERSION="one")
        self.assertEqual(self.activations(), [self.store("ant-one")])
        self.assertEqual(self.status()["activation"], "ok")

    def test_own_host_missing_from_the_flake_fails_the_activation(self):
        self.invoke(success=False, extra=self.self_activation("bee"), LOCK_VERSION="one")
        self.assertEqual(self.activations(), [])
        self.assertIn("Activation failed: the flake declares no host bee", self.status()["error"])
        self.assertEqual(self.status()["activation"], "failed")
        self.assertEqual(self.remote_git("show", "main:flake.lock"), '{"updated": "one"}')
        self.assertEqual(self.roots(), self.rooted(published="chat-one editor-one"))

    def test_activation_needs_a_built_system(self):
        result = subprocess.run(["bash", str(ACTIVATION), str(self.state / "candidates/ant"), "nixos-rebuild"],
                                env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("nothing was activated", result.stderr)
        self.assertEqual(self.commands(), [])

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
        self.assertEqual(self.roots(), roots | self.rooted(failed="chat-two editor-two generator-two"))
        status = self.status()
        self.assertEqual(status["status"], "failed")
        self.assertIsNone(status["pushed_commit"])
        self.assertEqual(status["hosts"], {"ant": "ok", "gear": "ok"})

    def test_package_of_a_removed_host_loses_its_root(self):
        self.invoke(LOCK_VERSION="one")
        self.invoke(LOCK_VERSION="two", HOSTS="gear")
        self.assertEqual(self.roots(), self.rooted(published="editor-one"))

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


class ReturnStoreSpaceTest(unittest.TestCase):
    """The closing steps of a run, with a fake collector and a fake trim."""

    def close(self, failing=(), stop_during=None):
        """Run the steps; return their result, the commands they ran and the metrics they left."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("nix-collect-garbage", "fstrim"):
                command = root / name
                wait = "sleep 30" if name == stop_during else ":"
                command.write_text(f'#!/bin/sh\necho "{name} $*" >> "{root}/log"\n{wait}\nexit {int(name in failing)}\n')
                command.chmod(0o700)
            metrics = root / "cleanup.prom"
            process = subprocess.Popen(
                ["bash", str(CLOSING_STEPS), str(metrics), "/some/store", "--delete-older-than", "3d"],
                env=os.environ | {"PATH": f"{root}:{os.environ['PATH']}"}, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
            )
            if stop_during:
                # As systemd stops a unit: every process of it gets the signal.
                log = root / "log"
                while not (log.exists() and stop_during in log.read_text()):
                    time.sleep(0.05)
                os.killpg(process.pid, signal.SIGTERM)
            process.stdout, process.stderr = process.communicate(timeout=20)
            self.metrics_mode = stat.S_IMODE(metrics.stat().st_mode) if metrics.exists() else None
            return process, (root / "log").read_text().splitlines(), metrics.read_text() if metrics.exists() else ""

    BOTH = ["nix-collect-garbage --delete-older-than 3d", "fstrim --verbose /some/store"]

    def test_collects_garbage_and_then_trims_the_filesystem_of_the_store(self):
        result, commands, _ = self.close()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(commands, self.BOTH)
        self.assertEqual(result.stderr, "")

    def test_failing_collection_is_reported_and_does_not_prevent_the_trim(self):
        result, commands, _ = self.close(failing=["nix-collect-garbage"])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(commands, self.BOTH)
        self.assertIn("garbage collection failed", result.stderr)

    def test_failing_trim_is_reported(self):
        result, commands, _ = self.close(failing=["fstrim"])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(commands, self.BOTH)
        self.assertIn("Trimming the filesystem of /some/store failed", result.stderr)

    SUCCEEDED, FAILED = "workstation_builder_cleanup_success 1\n", "workstation_builder_cleanup_success 0\n"

    def test_metrics_say_that_both_steps_succeeded(self):
        _, _, metrics = self.close()
        self.assertIn("# TYPE workstation_builder_cleanup_success gauge\n", metrics)
        self.assertTrue(metrics.endswith(self.SUCCEEDED), metrics)
        # Whatever ships the file reads it as another account.
        self.assertEqual(self.metrics_mode, 0o644)

    def test_metrics_say_that_a_step_failed(self):
        for step in ("nix-collect-garbage", "fstrim"):
            with self.subTest(step=step):
                _, _, metrics = self.close(failing=[step])
                self.assertTrue(metrics.endswith(self.FAILED), metrics)

    def test_metrics_say_that_the_steps_were_stopped(self):
        for step in ("nix-collect-garbage", "fstrim"):
            with self.subTest(step=step):
                result, _, metrics = self.close(stop_during=step)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(metrics.endswith(self.FAILED), metrics)


class CostlyBuilderOnlyTest(unittest.TestCase):
    """The selection rule on its own, as a function of path metadata."""

    def selected(self, info=None, derivation=None, threshold=10 * MIB):
        specification = importlib.util.spec_from_file_location("workstation_builder", SCRIPT)
        job = importlib.util.module_from_spec(specification)
        specification.loader.exec_module(job)
        path = {"narSize": 10 * MIB, "signatures": [], "deriver": "/store/editor.drv"} | (info or {})
        derivations = {"/store/editor.drv": {"env": {}} | (derivation or {})}
        return job.costly_builder_only({"/store/editor": path}, derivations, {"cache.example.org-1"},
                                       threshold) == ["/store/editor"]

    def test_unsigned_path_of_the_threshold_size_is_selected(self):
        self.assertTrue(self.selected())
        self.assertFalse(self.selected({"narSize": 10 * MIB - 1}))
        self.assertFalse(self.selected(threshold=10 * MIB + 1))

    def test_only_the_signature_of_an_upstream_cache_excludes_a_path(self):
        self.assertFalse(self.selected({"signatures": ["other-1:c2ln", "cache.example.org-1:c2ln"]}))
        self.assertTrue(self.selected({"signatures": ["other-1:c2ln", "cache.example.org-10:c2ln"]}))

    def test_path_without_a_known_derivation_is_excluded(self):
        self.assertFalse(self.selected({"deriver": None}))
        self.assertFalse(self.selected({"deriver": "/store/collected.drv"}))

    def test_local_only_derivation_is_excluded(self):
        # `false` is the empty string in the environment of a derivation.
        self.assertFalse(self.selected(derivation={"env": {"allowSubstitutes": ""}}))
        self.assertTrue(self.selected(derivation={"env": {"allowSubstitutes": "1"}}))

    def test_local_only_derivation_with_structured_attributes_is_excluded(self):
        # As buildEnv declares it: nothing of it shows in the environment.
        derivation = {"env": {"out": "/store/system-path"}, "structuredAttrs": {"allowSubstitutes": False}}
        self.assertFalse(self.selected(derivation=derivation))
        self.assertTrue(self.selected(derivation=derivation | {"structuredAttrs": {"allowSubstitutes": True}}))
        self.assertTrue(self.selected(derivation=derivation | {"structuredAttrs": {"pname": "editor"}}))


if __name__ == "__main__":
    unittest.main()
