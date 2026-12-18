"""Build and stage Beacon from a working tree or the published branch."""

import fcntl
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build/beacon"
REMOTE = "https://github.com/gavin-bender/vorssaint-utils.git"
BRANCH = "codex/beacon-launcher"
STAGED_APP = Path("build/stage.noindex/Beacon.app")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def fetch_revision(repo):
    run("git", "init", "--quiet", "--bare", repo)
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}
    ref = f"refs/heads/{BRANCH}"
    try:
        # A depth-one fetch can transfer a full pack even on a cache hit.
        head = run("git", "ls-remote", "--exit-code", REMOTE, ref, timeout=20,
                   env=env, stdout=subprocess.PIPE, text=True).stdout.split()[0]
        if subprocess.run(["git", "-C", repo, "cat-file", "-e", f"{head}^{{commit}}"],
                          stderr=subprocess.DEVNULL).returncode == 0:
            return head
        run("git", "-C", repo, "fetch", "--quiet", "--depth=1", "--no-tags",
            REMOTE, f"+{ref}:refs/remotes/origin/beacon", timeout=180, env=env)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        print(f"Beacon: could not fetch {BRANCH} ({error}).", file=sys.stderr)
        return None
    return run("git", "-C", repo, "rev-parse", "--verify", "refs/remotes/origin/beacon^{commit}",
               capture_output=True, text=True).stdout.strip()


def verified(app):
    if not (app / "Contents/MacOS/Beacon").is_file():
        return False
    return subprocess.run(["codesign", "--verify", "--deep", "--strict", app]).returncode == 0


def stage(source, revision, host, identity):
    # Never sign the cached bundle with the caller's identity.
    helper = host / "Contents/Helpers/Beacon.app"
    helper.parent.mkdir(parents=True, exist_ok=True)
    run("ditto", "--noextattr", "--noqtn", source / STAGED_APP, helper)
    run("plutil", "-replace", "OMNIWMBeaconGitHash", "-string", revision, host / "Contents/Info.plist")
    run("bash", ROOT / "Scripts/package-beacon.sh", host, identity, "--sign-staged")


def build_and_stage(source, revision, host, identity):
    run("zsh", "./build.sh", "--beacon", cwd=source)
    if not verified(source / STAGED_APP):
        sys.exit(f"Beacon: verification failed for {revision}")
    stage(source, revision, host, identity)


def package_local(source, host, identity):
    source = Path(source).resolve()
    if not (source / "build.sh").is_file() or not (
        source / "Sources/Vorssaint/Services/CommandBar/BeaconWorkspaceLaunch.swift"
    ).is_file():
        sys.exit("OMNIWM_BEACON_SOURCE must point to the Beacon fork of vorssaint-utils")
    revision = os.environ.get("OMNIWM_BEACON_SOURCE_REVISION")
    if not revision:
        result = subprocess.run(["git", "rev-parse", "HEAD"], cwd=source,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        revision = result.stdout.strip() if result.returncode == 0 else "unknown"
    print(f"Beacon: building working tree {source} (local-{revision})", flush=True)
    build_and_stage(source, f"local-{revision}", host, identity)


def package(host, identity):
    repo = CACHE / "objects.git"
    marker = CACHE / "last-successful"
    last = marker.read_text().strip() if marker.exists() else ""
    if not re.fullmatch("[0-9a-f]{40}", last):
        last = ""
    revision = fetch_revision(repo)
    if last and revision in (None, last) and verified(CACHE / last / STAGED_APP):
        reason = "offline fallback" if revision is None else "unchanged"
        print(f"Beacon: using cached {last} ({reason})", flush=True)
        stage(CACHE / last, last, host, identity)
        return
    if revision is None:
        sys.exit("Beacon: no verified build is cached. Reconnect and retry, set OMNIWM_BEACON_SOURCE "
                 "to a local Beacon checkout, or use OMNIWM_BEACON_SOURCE=off to skip Beacon.")

    print(f"Beacon: building {BRANCH} at {revision}", flush=True)
    # A rejected update must leave the last working source and bundle intact.
    with tempfile.TemporaryDirectory(dir=CACHE, prefix="candidate-") as temp:
        source = Path(temp)
        run("git", "--git-dir", repo, "--work-tree", source, "checkout", "--force", revision, "--", ".",
            cwd=source)
        build_and_stage(source, revision, host, identity)
        destination = CACHE / revision
        if destination.exists():
            shutil.rmtree(destination)
        source.rename(destination)
    pending = marker.with_suffix(".tmp")
    pending.write_text(revision + "\n")
    pending.replace(marker)
    if last and last != revision:
        shutil.rmtree(CACHE / last, ignore_errors=True)


def main(host, identity):
    source = os.environ.get("OMNIWM_BEACON_SOURCE")
    if source == "off":
        return
    if source and source != "upstream":
        package_local(source, host, identity)
        return

    CACHE.mkdir(parents=True, exist_ok=True)
    # Serialize fetches and cache promotion across simultaneous invocations.
    with (CACHE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        package(host, identity)


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]).resolve(), sys.argv[2])
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Beacon packaging failed: {error}")
