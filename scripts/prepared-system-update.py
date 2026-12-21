"""Prepare one replaceable NixOS candidate from the checkout's upstream; activate it only on request.

Another host, the builder, is the only writer of flake.lock. Preparation builds the
fetched upstream commit as it is; Apply fast-forwards the checkout to that commit.
"""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile


SERVICE = "frkl-update-prepare.service"
CURRENT_SYSTEM = Path("/run/current-system")


class UpdateError(Exception):
    pass


def now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def run(*command, cwd=None, data=None, capture=False, quiet=False):
    result = subprocess.run(
        [str(part) for part in command], cwd=cwd, input=data,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.DEVNULL if quiet else None, check=True,
    )
    return result.stdout if capture else None


def atomic_write(path, data):
    descriptor, temporary = tempfile.mkstemp(prefix=f".{path.name}-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            if path.exists():
                os.fchmod(stream.fileno(), stat.S_IMODE(path.stat().st_mode))
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def write_json(path, value):
    atomic_write(path, (json.dumps(value, indent=2) + "\n").encode())


class Updates:
    def __init__(self, args):
        self.args = args
        self.repo = Path(args.repository).resolve()
        self.state = Path(args.state_dir).resolve()
        self.generations = self.state / "candidates"
        self.ready = self.state / "ready"
        self.last_run = self.state / "last-run.json"

    @contextmanager
    def locked(self):
        self.state.mkdir(parents=True, exist_ok=True, mode=0o700)
        with (self.state / "lock").open("a") as stream:
            try:
                fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise UpdateError("Preparation or Apply is already running; try again later.") from error
            yield

    def notify(self, title, message, urgency="normal"):
        try:
            subprocess.run(
                ["notify-send", "--app-name=System updates", f"--urgency={urgency}",
                 title, message], check=True, timeout=10,
            )
        except (OSError, subprocess.SubprocessError) as error:
            print(f"Desktop notification unavailable: {error}", file=sys.stderr)

    def git(self, *args, quiet=False):
        return run("git", *args, cwd=self.repo, capture=True, quiet=quiet).decode().strip()

    def fetch_upstream(self):
        """Fetch the current branch's upstream; only its remote-tracking ref moves."""
        try:
            branch = self.git("symbolic-ref", "--quiet", "--short", "HEAD", quiet=True)
        except subprocess.CalledProcessError as error:
            raise UpdateError("The checkout is not on a branch; nothing was prepared.") from error
        try:
            upstream = self.git("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}", quiet=True)
            remote = self.git("config", f"branch.{branch}.remote", quiet=True)
            merge = self.git("config", f"branch.{branch}.merge", quiet=True)
        except subprocess.CalledProcessError as error:
            raise UpdateError(f"Branch {branch} has no upstream; nothing was prepared.") from error
        try:
            run("git", "fetch", "--no-tags", "--no-write-fetch-head", remote, merge, cwd=self.repo)
        except subprocess.CalledProcessError as error:
            raise UpdateError(f"Fetching {upstream} failed; nothing was prepared.") from error
        return upstream, self.git("rev-parse", "--verify", "@{upstream}^{commit}")

    def fast_forward_blocker(self, commit):
        """Why the checkout cannot fast-forward to commit, or None when it can."""
        try:
            self.git("cat-file", "-e", f"{commit}^{{commit}}", quiet=True)
        except subprocess.CalledProcessError:
            return "The candidate's commit is missing from the checkout; prepare again."
        if self.git("--no-optional-locks", "status", "--porcelain", "--untracked-files=no"):
            return ("The checkout has uncommitted changes to tracked files, and the candidate "
                    "does not contain them. Commit or stash them, or use njust switch to "
                    "activate the checkout as it is.")
        ancestor = subprocess.run(["git", "merge-base", "--is-ancestor", "HEAD", commit], cwd=self.repo)
        if ancestor.returncode == 1:
            return ("The checkout has moved since preparation (it diverged from or is newer "
                    "than the candidate's commit); prepare again.")
        if ancestor.returncode:
            raise UpdateError("Could not compare the checkout with the candidate's commit.")
        return None

    def candidate(self):
        if not self.ready.is_symlink():
            raise UpdateError("No prepared update. Run just prepare first.")
        candidate = self.ready.resolve(strict=True)
        if candidate.parent != self.generations or not candidate.name.startswith("candidate-"):
            raise UpdateError("Invalid candidate location.")
        metadata = json.loads((candidate / "metadata.json").read_text())
        if metadata["host"] != self.args.host or metadata["repository"] != str(self.repo):
            raise UpdateError("The candidate belongs to another host or checkout.")
        if "commit" not in metadata or "fingerprint" in metadata:
            raise UpdateError("The candidate was prepared by an older version of this tool; prepare again.")
        return candidate, metadata

    def cleanup(self, keep):
        # These are our own individual candidate directories, never the state root.
        for candidate in self.generations.iterdir():
            if (candidate != keep and candidate.name.startswith("candidate-")
                    and candidate.is_dir() and not candidate.is_symlink()):
                shutil.rmtree(candidate)

    def prepare(self):
        with self.locked():
            self.generations.mkdir(exist_ok=True)
            previous = self.ready.resolve() if self.ready.is_symlink() else None
            self.cleanup(previous)
            candidate = Path(tempfile.mkdtemp(prefix="candidate-", dir=self.generations))
            started = now()
            write_json(self.last_run, {"status": "preparing", "started_at": started})
            try:
                upstream, commit = self.fetch_upstream()
                # Exactly the fetched commit: local commits and changes are not built.
                source = candidate / "source"
                source.mkdir()
                archive = run("git", "archive", "--format=tar", commit,
                              cwd=self.repo, capture=True)
                run("tar", "-xf", "-", "-C", source, data=archive)
                print(f"Building {self.args.host} from {upstream} at {commit[:12]}", flush=True)
                run("nix", "build", "--no-write-lock-file", "--out-link", candidate / "system",
                    "--max-jobs", self.args.max_jobs, "--cores", self.args.cores,
                    f"path:.#nixosConfigurations.{self.args.host}.config.system.build.toplevel",
                    cwd=source)
                system = (candidate / "system").resolve(strict=True)
                if not (system / "bin/switch-to-configuration").is_file():
                    raise UpdateError("The build did not produce a NixOS system.")
                metadata = {
                    "host": self.args.host, "repository": str(self.repo),
                    "upstream": upstream, "commit": commit,
                    "system": str(system), "started_at": started, "prepared_at": now(),
                }
                write_json(candidate / "metadata.json", metadata)
                replacement = self.state / "ready.new"
                replacement.unlink(missing_ok=True)
                replacement.symlink_to(candidate.relative_to(self.state))
                os.replace(replacement, self.ready)
                # The result link stays at its original absolute path: Nix's
                # indirect GC root therefore remains valid after publication.
                self.cleanup(candidate)
                write_json(self.last_run, {"status": "ready", "finished_at": now()})
            except (OSError, subprocess.SubprocessError, UpdateError) as error:
                if self.ready.resolve() != candidate:
                    shutil.rmtree(candidate)
                write_json(self.last_run, {"status": "failed", "finished_at": now(), "error": str(error)})
                self.notify("System update preparation failed",
                            f"Run journalctl --user -u {SERVICE}. The previous candidate is retained.", "critical")
                raise
            if system != CURRENT_SYSTEM.resolve():
                self.notify("System update ready", f"{self.args.host}: run njust apply {self.args.host} when convenient.")
            else:
                print("Prepared system is already current; no desktop notification sent.")
            print(f"Ready: {system}")

    def apply(self):
        with self.locked():
            candidate, metadata = self.candidate()
            if metadata.get("applied_at"):
                raise UpdateError("This candidate was already applied. Prepare a new update first.")
            system = (candidate / "system").resolve(strict=True)
            if str(system) != metadata["system"] or not (system / "bin/switch-to-configuration").is_file():
                raise UpdateError("The candidate system is missing or changed; prepare again.")
            commit = metadata["commit"]
            blocker = self.fast_forward_blocker(commit)
            if blocker:
                raise UpdateError(f"{blocker} Nothing was applied.")
            # The fast-forward brings the candidate's flake.lock; nothing is merged or committed.
            try:
                run("git", "merge", "--ff-only", "--no-stat", commit, cwd=self.repo)
            except subprocess.CalledProcessError as error:
                raise UpdateError("Git refused to fast-forward the checkout (see above); nothing was applied.") from error
            # --store-path bypasses evaluation/building while retaining the normal
            # NixOS generation, bootloader, activation and rollback machinery.
            system_changed = system != CURRENT_SYSTEM.resolve()
            try:
                run("sudo", self.args.rebuild_command, "switch", "--no-reexec", "--store-path", system)
            except subprocess.CalledProcessError as error:
                raise UpdateError(f"Activation failed. The checkout is now at {commit[:12]}; "
                                  "run apply again to retry.") from error
            metadata["applied_at"] = now()
            write_json(candidate / "metadata.json", metadata)
            if system_changed:
                self.notify("System update applied", f"{self.args.host}: the prepared system is now active.")
            print(f"Applied the prepared system; the checkout is at {commit[:12]}.")

    def status(self):
        if self.last_run.exists():
            print("Last preparation:", json.dumps(json.loads(self.last_run.read_text()), indent=2))
        if self.ready.is_symlink():
            candidate, metadata = self.candidate()
            print("Candidate:", json.dumps(metadata, indent=2))
            print("Snapshot:", candidate / "source")
            print("Candidate commit:", metadata["commit"])
            if not metadata.get("applied_at"):
                blocker = self.fast_forward_blocker(metadata["commit"])
                print("Checkout can fast-forward to it:", "yes" if blocker is None else f"no. {blocker}")
            print("Package changes from the running system:", flush=True)
            changes = run("nix", "store", "diff-closures", "/run/current-system",
                          metadata["system"], capture=True).decode().strip()
            print(changes or "No package version or significant store-size changes.")
        else:
            print("No prepared update.")
        print(f"Logs: journalctl --user -u {SERVICE}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--state-dir", required=True)
    parser.add_argument("--host", required=True)
    parser.add_argument("--rebuild-command", required=True)
    parser.add_argument("--max-jobs", default="1")
    parser.add_argument("--cores", default="2")
    parser.add_argument("action", choices=["start", "prepare", "status", "apply"])
    args = parser.parse_args()
    os.umask(0o077)
    updates = Updates(args)
    try:
        if args.action == "start":
            run("systemctl", "--user", "start", "--no-block", SERVICE)
            print("Preparation started in the background. Run just update-status for details.")
        else:
            getattr(updates, args.action)()
    except (OSError, ValueError, subprocess.SubprocessError, UpdateError) as error:
        print(f"System update: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
