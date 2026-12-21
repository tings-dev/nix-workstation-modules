"""Update flake.lock in a clean clone, build every host, publish only if all build.

The job never activates a system. The last two published builds of each host
stay registered as garbage-collector roots so they can be served as a cache.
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


COMMIT_MESSAGE = "chore: update flake.lock"
# Host names become directory names and parts of a flake attribute path.
HOST_NAME = re.compile(r"[A-Za-z0-9_-]+")


class BuilderError(Exception):
    pass


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def run(*command, cwd=None, env=None, capture=False):
    result = subprocess.run(
        [str(part) for part in command], cwd=cwd, env=env,
        stdout=subprocess.PIPE if capture else None, check=True,
    )
    return result.stdout.decode() if capture else None


def succeeds(*command, cwd):
    return subprocess.run([str(part) for part in command], cwd=cwd).returncode == 0


def write_json(path, value):
    descriptor, temporary = tempfile.mkstemp(prefix=f".{path.name}-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(json.dumps(value, indent=2) + "\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, 0o644)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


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

    def build(self, host):
        link = self.candidates / host
        link.unlink(missing_ok=True)
        print(f"Building {host}", flush=True)
        built = succeeds("nix", "build", f".#nixosConfigurations.{host}.config.system.build.toplevel",
                         "--out-link", link, cwd=self.checkout)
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

    def add_root(self, link, store_path):
        # nix-store replaces the link and registers it as an indirect root; a
        # renamed link would leave the registered root dangling.
        run("nix-store", "--add-root", link, "--realise", store_path, capture=True)

    def promote(self, hosts):
        for host in hosts:
            target = os.readlink(self.candidates / host)
            directory = self.roots / host
            current = directory / "current"
            if current.is_symlink() and os.readlink(current) == target:
                continue
            directory.mkdir(parents=True, exist_ok=True)
            if current.is_symlink():
                self.add_root(directory / "previous", os.readlink(current))
            self.add_root(current, target)
            print(f"Published {host}: {target}")
        for directory in self.roots.iterdir():
            if directory.name not in hosts:
                remove(directory)

    def run(self):
        status = {"finished_at": None, "base_commit": None, "pushed_commit": None, "update": None,
                  "hosts": {}, "check": None, "status": "failed", "error": None}
        try:
            status["base_commit"] = self.sync()
            print(f"Updating inputs: {self.args.update_command}", flush=True)
            updated = succeeds("sh", "-c", self.args.update_command, cwd=self.checkout)
            status["update"] = "ok" if updated else "failed"
            if not updated:
                raise BuilderError("The lock update command failed. Nothing was published.")
            hosts = self.hosts()
            self.candidates.mkdir(exist_ok=True)
            for stale in self.candidates.iterdir():
                if stale.name not in hosts:
                    remove(stale)
            for host in hosts:
                status["hosts"][host] = self.build(host)
            status["check"] = "ok" if succeeds("nix", "flake", "check", cwd=self.checkout) else "failed"
            failed = [host for host, result in status["hosts"].items() if result != "ok"]
            if status["check"] != "ok":
                failed.append("nix flake check")
            if failed:
                raise BuilderError(f"Failed: {', '.join(failed)}. Nothing was published.")
            status["pushed_commit"] = self.publish()
            self.roots.mkdir(exist_ok=True)
            self.promote(hosts)
            status["status"] = "ok"
        except (OSError, ValueError, subprocess.SubprocessError, BuilderError) as error:
            status["error"] = str(error)
            raise
        finally:
            status["finished_at"] = now()
            write_json(self.state / "status.json", status)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--state-dir", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--branch", default="main")
    parser.add_argument("--git-name", default="workstation-builder")
    parser.add_argument("--git-email", default="workstation-builder@localhost")
    parser.add_argument("--update-command", default="nix flake update",
                        help="Shell command that updates flake.lock, run in the clone.")
    args = parser.parse_args()
    builder = Builder(args)
    try:
        with builder.locked():
            builder.run()
    except (OSError, ValueError, subprocess.SubprocessError, BuilderError) as error:
        print(f"Workstation builder: {error}", file=sys.stderr)
        return 1
    print("All hosts and checks built.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
