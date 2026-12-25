"""Update flake.lock in a clean clone, build every host, publish only if all build.

The costly builder-only packages of the latest published generation stay
registered as garbage-collector roots so they can be served as a binary cache;
everything else a run built or fetched is released. A failed run keeps the ones
it built as a second set for its retry.
The job activates nothing, unless it is given an activation command: then a run
that built everything activates the system of the host it runs on, after
publishing the lock and before releasing what it fetched.
Each run leaves its result in status.json and, as Prometheus text, metrics.prom.
"""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time


COMMIT_MESSAGE = "chore: update flake.lock"
# Host names become directory names and parts of a flake attribute path.
HOST_NAME = re.compile(r"[A-Za-z0-9_-]+")
# The two sets of kept packages, as directories of roots.
PUBLISHED, FAILED = "published", "failed"


class BuilderError(Exception):
    pass


class ActivationError(BuilderError):
    """The run did everything else: it published and keeps the packages."""


FAILURES = (OSError, ValueError, subprocess.SubprocessError, BuilderError)


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def run(*command, cwd=None, env=None, capture=False, stdin=None):
    result = subprocess.run(
        [str(part) for part in command], cwd=cwd, env=env,
        input=None if stdin is None else stdin.encode(),
        stdout=subprocess.PIPE if capture else None, check=True,
    )
    return result.stdout.decode() if capture else None


def succeeds(*command, cwd):
    return subprocess.run([str(part) for part in command], cwd=cwd).returncode == 0


def write_file(path, text):
    descriptor, temporary = tempfile.mkstemp(prefix=f".{path.name}-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(text)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, 0o644)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def timed(action):
    """The action's result and how many seconds it took."""
    started = time.monotonic()
    result = action()
    return result, round(time.monotonic() - started, 3)


def seconds(timestamp):
    return int(datetime.fromisoformat(timestamp).timestamp())


def is_timestamp(value):
    try:
        seconds(value)
    except (TypeError, ValueError):
        return False
    return True


def is_builder_only(info, upstream):
    """Whether no upstream cache, given by the names of their keys, signed the path."""
    return not any(signature.partition(":")[0] in upstream for signature in info["signatures"])


def is_substitutable(derivation):
    """Whether other hosts may fetch what the derivation builds.

    With structured attributes, as buildEnv has them, the environment does not
    show `allowSubstitutes`. In the environment a false value is "".
    """
    if derivation.get("structuredAttrs"):
        return derivation["structuredAttrs"].get("allowSubstitutes", True)
    return derivation["env"].get("allowSubstitutes", "1") == "1"


def costly_builder_only(paths, derivations, upstream, threshold):
    """The store paths worth keeping, out of `nix path-info` metadata.

    Those are the builder-only packages other hosts are able to fetch and whose
    own size reaches the threshold. `derivations` holds the known ones by path;
    a path without one is not a package.
    """
    return sorted(
        path for path, info in paths.items()
        if info["narSize"] >= threshold
        and is_builder_only(info, upstream)
        and info["deriver"] in derivations
        and is_substitutable(derivations[info["deriver"]])
    )


def metrics(status):
    """The run as Prometheus text, for a textfile collector.

    The built host is `built_host`: shippers set `host` to the sender.
    """
    success = status["last_success"]
    lines = []

    def gauge(name, description, samples):
        if samples:
            lines.extend([f"# HELP {name} {description}", f"# TYPE {name} gauge"])
            lines.extend(f"{name}{labels} {value}" for labels, value in samples)

    gauge("workstation_builder_run_success",
          "Whether the last run built every host and check, published the lock and, "
          "where it has to, activated the builder's own system.",
          [("", int(status["status"] == "ok"))])
    gauge("workstation_builder_last_run_timestamp_seconds", "When the last run finished.",
          [("", seconds(status["finished_at"]))])
    gauge("workstation_builder_last_success_timestamp_seconds", "When the last successful run finished.",
          [("", seconds(success["finished_at"]))] if success["finished_at"] else [])
    gauge("workstation_builder_published_info", "Commit of the last successful run.",
          [(f'{{revision="{success["commit"]}"}}', 1)] if success["commit"] else [])
    gauge("workstation_builder_activation_success",
          "Whether the last run activated the builder's own system, if it tried to.",
          [("", int(status["activation"] == "ok"))] if status["activation"] else [])
    gauge("workstation_builder_host_build_success", "Whether the host built in the last run.",
          [(f'{{built_host="{host}"}}', int(result == "ok")) for host, result in sorted(status["hosts"].items())])
    durations = status["durations"]
    gauge("workstation_builder_run_duration_seconds", "How long the last run took.", [("", durations["run"])])
    gauge("workstation_builder_step_duration_seconds",
          "How long the last run spent updating the lock and building the flake checks.",
          [(f'{{step="{step}"}}', durations[step]) for step in ("update", "check") if durations[step] is not None])
    gauge("workstation_builder_host_build_duration_seconds",
          "How long the host's build took in the last run, whatever its result.",
          [(f'{{built_host="{host}"}}', taken) for host, taken in sorted(durations["hosts"].items())])
    gauge("workstation_builder_host_last_success_timestamp_seconds", "When the host last built.",
          [(f'{{built_host="{host}"}}', seconds(built)) for host, built in sorted(success["hosts"].items())])
    gauge("workstation_builder_kept_size_bytes",
          "Size of the kept builder-only packages of the published hosts with their runtime dependencies.",
          [("", status["kept_size"])] if status["kept_size"] is not None else [])
    return "\n".join(lines) + "\n"


def remove(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink(missing_ok=True)


class Builder:
    def __init__(self, args):
        self.args = args
        self.state = Path(args.state_dir).resolve()
        self.checkout = self.state / "checkout"
        self.candidates = self.state / "candidates"
        self.roots = self.state / "roots"

    @contextmanager
    def locked(self):
        self.state.mkdir(parents=True, exist_ok=True)
        with (self.state / "lock").open("a") as stream:
            try:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise BuilderError(f"Another run holds {self.state / 'lock'}; try again later.") from error
            yield

    def git(self, *args, env=None, capture=False):
        return run("git", *args, cwd=self.checkout, env=env, capture=capture)

    def sync(self):
        """Make the clone exactly origin/<branch>; return that commit."""
        branch = self.args.branch
        if not (self.checkout / ".git").is_dir():
            remove(self.checkout)
            run("git", "clone", "--quiet", "--no-checkout", self.args.repository, self.checkout)
        self.git("remote", "set-url", "origin", self.args.repository)
        self.git("fetch", "--quiet", "--prune", "origin",
                 f"+refs/heads/{branch}:refs/remotes/origin/{branch}")
        # A forced checkout with -B is a hard reset that also leaves any other
        # branch or detached HEAD someone may have switched to in this clone.
        self.git("checkout", "--quiet", "--force", "-B", branch, f"origin/{branch}")
        self.git("clean", "--quiet", "-ffdx")
        return self.git("rev-parse", "HEAD", capture=True).strip()

    def hosts(self):
        hosts = json.loads(run("nix", "eval", "--json", ".#nixosConfigurations",
                               "--apply", "builtins.attrNames", cwd=self.checkout, capture=True))
        if not hosts:
            raise BuilderError("The flake declares no nixosConfigurations.")
        for host in hosts:
            if not HOST_NAME.fullmatch(host):
                raise BuilderError(f"Unsupported host name: {host!r}")
        return hosts

    def system(self, host):
        return f".#nixosConfigurations.{host}.config.system.build.toplevel"

    def build(self, host):
        link = self.candidates / host
        link.unlink(missing_ok=True)
        print(f"Building {host}", flush=True)
        built = succeeds("nix", "build", self.system(host), "--out-link", link, cwd=self.checkout)
        return "ok" if built and link.is_symlink() else "failed"

    def publish(self):
        """Commit and push flake.lock if it changed; return the pushed commit."""
        if not self.git("status", "--porcelain", "--", "flake.lock", capture=True).strip():
            print("flake.lock is unchanged; nothing to push.")
            return None
        identity = {
            "GIT_AUTHOR_NAME": self.args.git_name, "GIT_AUTHOR_EMAIL": self.args.git_email,
            "GIT_COMMITTER_NAME": self.args.git_name, "GIT_COMMITTER_EMAIL": self.args.git_email,
        }
        self.git("add", "--", "flake.lock")
        self.git("commit", "--quiet", "--no-verify", "-m", COMMIT_MESSAGE, "--", "flake.lock",
                 env=os.environ | identity)
        try:
            self.git("push", "--quiet", "--no-verify", "origin", f"HEAD:{self.args.branch}")
        except subprocess.CalledProcessError as error:
            raise BuilderError(
                f"Pushing to {self.args.branch} failed (did the remote move?); nothing was published."
            ) from error
        return self.git("rev-parse", "HEAD", capture=True).strip()

    def activate(self):
        """Activate the system built for this job's host; return None if it is already running."""
        link = self.candidates / self.args.host
        if not link.is_symlink():
            raise ActivationError(f"Activation failed: the flake declares no host {self.args.host}. "
                                  "The lock stays published.")
        system = link.resolve()
        if system == Path(self.args.current_system).resolve():
            print(f"{system} is already running; nothing to activate.")
            return None
        print(f"Activating {system}", flush=True)
        # The command finds the system through the link, a root that lasts until
        # the end of the run. By then the system profile holds the system.
        if not succeeds("sh", "-c", self.args.activation_command, cwd=self.checkout):
            raise ActivationError(f"Activation of {system} failed, with the command: "
                                  f"{self.args.activation_command}. The lock stays published.")
        return "ok"

    def add_root(self, link, store_path):
        # nix-store replaces the link and registers it as an indirect root; a
        # renamed link would leave the registered root dangling.
        run("nix-store", "--add-root", link, "--realise", store_path, capture=True)

    def path_info(self, paths, closure=False):
        """Metadata of the store paths, on request with all their runtime dependencies."""
        shown = json.loads(run("nix", "path-info", "--json", "--json-format", "1",
                               *(["--recursive"] if closure else []), "--stdin",
                               stdin="\n".join(paths), capture=True))
        return {path: info for path, info in shown.items() if info}

    def costly(self, paths):
        """Select from the paths by their metadata, looking up what that needs."""
        # A key and a signature made with it start with the same name.
        upstream = {key.partition(":")[0] for key in
                    run("nix", "config", "show", "trusted-public-keys", capture=True).split()}
        # The store does not always have the derivation a path names.
        derivers = {Path(info["deriver"]).name: info["deriver"] for info in paths.values()
                    if is_builder_only(info, upstream) and info["deriver"] and os.path.exists(info["deriver"])}
        shown = json.loads(run("nix", "derivation", "show", "--stdin",
                               stdin="\n".join(derivers.values()), capture=True))
        if shown.get("version") != 4:
            raise BuilderError("`nix derivation show` answers in a format this job does not know.")
        derivations = {derivers[name]: derivation for name, derivation in shown["derivations"].items()}
        return costly_builder_only(paths, derivations, upstream, self.args.keep_threshold_mib * 1024 * 1024)

    def keep(self, name, paths):
        """Make the paths the roots of the set; the old ones go last."""
        directory = self.roots / name
        directory.mkdir(parents=True, exist_ok=True)
        wanted = {Path(path).name: path for path in paths}
        for link, path in wanted.items():
            if not (directory / link).is_symlink():
                self.add_root(directory / link, path)
                print(f"Keeping {path}")
        for link in directory.iterdir():
            if link.name not in wanted:
                remove(link)

    def kept(self, name):
        directory = self.roots / name
        return [os.readlink(link) for link in directory.iterdir()] if directory.is_dir() else []

    def keep_built(self, hosts):
        """Keep what a failed run built of the hosts, so a retry need not build it again."""
        try:
            outputs = set()
            for host in hosts:
                # The host may have no system to look at, but what it would
                # consist of is known, unless it does not even evaluate.
                try:
                    derivation = run("nix", "path-info", "--derivation", self.system(host),
                                     cwd=self.checkout, capture=True).strip()
                except subprocess.CalledProcessError:
                    print(f"{host} does not evaluate; nothing built only for it is kept.", file=sys.stderr)
                    continue
                outputs.update(run("nix-store", "--query", "--requisites", "--include-outputs", derivation,
                                   capture=True).split())
            paths = self.path_info(path for path in outputs if not path.endswith(".drv"))
            # Paths with a content address are downloads, such as sources.
            built = self.costly({path: info for path, info in paths.items() if not info["ca"]})
            self.keep(FAILED, set(built) - set(self.kept(PUBLISHED)))
        except FAILURES as error:
            print(f"Could not keep what this run built: {error}", file=sys.stderr)

    def replace_whole_systems(self):
        """Root the packages of the published systems instead of the systems.

        Earlier versions of this job rooted two whole systems per host, as
        <host>/current and <host>/previous.
        """
        if not self.roots.is_dir():
            return
        hosts = [directory for directory in self.roots.iterdir() if directory.name not in (PUBLISHED, FAILED)]
        if not hosts:
            return
        systems = [os.readlink(directory / "current") for directory in hosts if (directory / "current").exists()]
        self.keep(PUBLISHED, self.costly(self.path_info(systems, closure=True)))
        for directory in hosts:
            remove(directory)

    def kept_size(self):
        """Bytes the published set takes with its runtime dependencies, if that can be told."""
        try:
            return sum(info["narSize"] for info in self.path_info(self.kept(PUBLISHED), closure=True).values())
        except FAILURES as error:
            print(f"Could not measure the kept packages: {error}", file=sys.stderr)
            return None

    def last_success(self):
        """What the previous run recorded as last successes, if it is usable."""
        try:
            previous = json.loads((self.state / "status.json").read_text())["last_success"]
            hosts = {host: built for host, built in previous["hosts"].items()
                     if HOST_NAME.fullmatch(host) and is_timestamp(built)}
            finished, commit = previous["finished_at"], previous["commit"]
            if not (is_timestamp(finished) and re.fullmatch(r"[0-9a-f]{7,64}", commit)):
                finished = commit = None
            return {"finished_at": finished, "commit": commit, "hosts": hosts}
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            return {"finished_at": None, "commit": None, "hosts": {}}

    def run(self):
        status = {"finished_at": None, "base_commit": None, "pushed_commit": None, "update": None,
                  "hosts": {}, "check": None, "activation": None, "status": "failed", "error": None,
                  "last_success": self.last_success(), "kept_size": None,
                  "durations": {"run": None, "update": None, "check": None, "hosts": {}}}
        durations = status["durations"]
        started = time.monotonic()
        hosts = None
        try:
            self.replace_whole_systems()
            status["base_commit"] = self.sync()
            print(f"Updating inputs: {self.args.update_command}", flush=True)
            updated, durations["update"] = timed(
                lambda: succeeds("sh", "-c", self.args.update_command, cwd=self.checkout))
            status["update"] = "ok" if updated else "failed"
            if not updated:
                raise BuilderError("The lock update command failed. Nothing was published.")
            hosts = self.hosts()
            self.candidates.mkdir(exist_ok=True)
            for host in hosts:
                status["hosts"][host], durations["hosts"][host] = timed(lambda: self.build(host))
            checked, durations["check"] = timed(lambda: succeeds("nix", "flake", "check", cwd=self.checkout))
            status["check"] = "ok" if checked else "failed"
            failed = [host for host, result in status["hosts"].items() if result != "ok"]
            if status["check"] != "ok":
                failed.append("nix flake check")
            if failed:
                raise BuilderError(f"Failed: {', '.join(failed)}. Nothing was published.")
            status["pushed_commit"] = self.publish()
            systems = [os.readlink(self.candidates / host) for host in hosts]
            self.keep(PUBLISHED, self.costly(self.path_info(systems, closure=True)))
            remove(self.roots / FAILED)
            # Last, so that neither a failed activation nor a switch that takes
            # this job down costs the other hosts the packages just published.
            if self.args.activation_command:
                status["activation"] = self.activate()
            status["status"] = "ok"
        except ActivationError as error:
            # Everything built, so there is nothing to keep for a retry.
            status["activation"] = "failed"
            status["error"] = str(error)
            raise
        except FAILURES as error:
            status["error"] = str(error)
            # A run that never got to building has nothing to put in the place
            # of what an earlier failed run built.
            if status["hosts"]:
                self.keep_built(hosts)
            raise
        finally:
            remove(self.candidates)
            status["kept_size"] = self.kept_size()
            finished = status["finished_at"] = now()
            durations["run"] = round(time.monotonic() - started, 3)
            success = status["last_success"]
            success["hosts"].update({host: finished for host, result in status["hosts"].items() if result == "ok"})
            if hosts is not None:
                success["hosts"] = {host: built for host, built in success["hosts"].items() if host in hosts}
            if status["status"] == "ok":
                success["finished_at"] = finished
                success["commit"] = status["pushed_commit"] or status["base_commit"]
            write_file(self.state / "status.json", json.dumps(status, indent=2) + "\n")
            write_file(self.state / "metrics.prom", metrics(status))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--branch", default="main")
    parser.add_argument("--git-name", default="workstation-builder")
    parser.add_argument("--git-email", default="workstation-builder@localhost")
    parser.add_argument("--keep-threshold-mib", type=int, default=10,
                        help="Own size from which a builder-only package is costly enough to keep.")
    parser.add_argument("--update-command", default="nix flake update",
                        help="Shell command that updates flake.lock, run in the clone.")
    parser.add_argument("--host", help="Name of the host this job runs on, as the flake calls it.")
    parser.add_argument("--activation-command",
                        help="Shell command that activates the system to which candidates/HOST in the state "
                             "directory points. Without it the job activates nothing.")
    parser.add_argument("--current-system", default="/run/current-system",
                        help="Link to the running system, which is not activated again.")
    args = parser.parse_args()
    if args.activation_command and not args.host:
        parser.error("--activation-command needs --host")
    builder = Builder(args)
    try:
        with builder.locked():
            builder.run()
    except FAILURES as error:
        print(f"Workstation builder: {error}", file=sys.stderr)
        return 1
    print("All hosts and checks built.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
