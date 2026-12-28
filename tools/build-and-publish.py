"""Build Inkwell on GitHub and update the existing SideStore source.

Run Build-Inkwell.cmd from this workspace. The release checkout is the source
of truth. Safe changes from the workspace are copied when their baseline
matches the release checkout. No credentials are written to disk by this tool.
"""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CHECKOUT = ROOT / "release-work-toolbar"
STATE = ROOT / ".inkwell-release-state.json"
OUTPUT = ROOT / ".inkwell-builds"
REPO = "SmartB3Con/inkwell"
USER = os.environ.get("INKWELL_GH_USER", "SmartB3Con")
SCOPE = ["Inkwell.swiftpm", "NativeCodex", ".github/workflows", "tools",
         "project.yml", "REQUIREMENTS.md", "README.md", "SIDESTORE-SETUP.md",
         "SPECIFICATION-TOPICS.md", "Build-Inkwell.cmd"]
ENV = os.environ.copy()
ENV["GH_PROMPT_DISABLED"] = "1"


class Failure(Exception):
    pass


@contextmanager
def release_lock():
    OUTPUT.mkdir(exist_ok=True)
    with (OUTPUT / "release.lock").open("a+b") as lock:
        if lock.seek(0, os.SEEK_END) == 0:
            lock.write(b"0")
            lock.flush()
        lock.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            raise Failure("Another Inkwell release command is already running.") from exc
        yield


def command(args, cwd=CHECKOUT, capture=True, attempts=1):
    for attempt in range(attempts):
        try:
            result = subprocess.run(args, cwd=cwd, env=ENV, text=True,
                                    stdout=subprocess.PIPE if capture else None,
                                    stderr=subprocess.PIPE if capture else None,
                                    encoding="utf-8", errors="replace")
        except OSError as exc:
            raise Failure(f"Cannot run {args[0]}: {exc}") from exc
        if result.returncode == 0:
            return (result.stdout or "").strip()
        detail = (result.stderr or result.stdout or "").strip()
        if attempt + 1 < attempts:
            print(f"{args[0]} failed; retrying in {5 * (attempt + 1)}s.", flush=True)
            time.sleep(5 * (attempt + 1))
            continue
        raise Failure(f"{args[0]} {' '.join(args[1:4])} failed (exit {result.returncode}).\n{detail[-5000:]}")
    raise AssertionError("unreachable")


def gh(*args, attempts=3):
    return command(["gh", *args], attempts=attempts)


def git(*args, cwd=CHECKOUT):
    return command(["git", *args], cwd=cwd)


def fingerprint(path):
    if not path.is_file() or path.is_symlink():
        return None
    data = path.read_bytes()
    try:
        if b"\0" not in data:
            data.decode("utf-8")
            data = data.replace(b"\r\n", b"\n")
    except UnicodeDecodeError:
        pass
    return hashlib.sha256(data).hexdigest()


def snapshot(folder):
    # Git's ignore rules exclude build products and nested checkouts.
    names = git("ls-files", "-z", "--cached", "--others", "--exclude-standard",
                "--", *SCOPE, cwd=folder).split("\0")
    result = {}
    for name in names:
        if not name or Path(name).is_absolute() or ".." in Path(name).parts:
            continue
        value = fingerprint(folder / name)
        if value:
            result[name] = value
    return result


def save_state(root_files, release_files):
    temporary = STATE.with_suffix(".tmp")
    temporary.write_text(json.dumps({"root": root_files, "release": release_files},
                                    indent=2), encoding="utf-8")
    temporary.replace(STATE)


def sync_workspace(checkout_only):
    if not STATE.exists():
        raise Failure("Workspace baseline is missing. Run Build-Inkwell.cmd --init-baseline once, "
                      "then run it again. The baseline does not upload files.")
    state = json.loads(STATE.read_text(encoding="utf-8"))
    current = snapshot(ROOT)
    release = snapshot(CHECKOUT)
    if checkout_only:
        return
    changes = [name for name in sorted(set(state["root"]) | set(current))
               if state["root"].get(name) != current.get(name)]
    conflicts = []
    for name in changes:
        old_root = state["root"].get(name)
        old_release = state["release"].get(name)
        new_release = release.get(name)
        if current.get(name) == new_release:
            continue
        if old_root != old_release or new_release != old_release:
            conflicts.append(name)
    if conflicts:
        raise Failure("Workspace files differ from the release checkout and need a merge:\n  "
                      + "\n  ".join(conflicts[:30])
                      + "\nEdit the matching files under release-work-toolbar, then run "
                        "Build-Inkwell.cmd --checkout-only. Your files were left unchanged.")
    for name in changes:
        if current.get(name) == release.get(name):
            continue
        source, target = ROOT / name, CHECKOUT / name
        if name in current:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
        elif target.is_file():
            target.unlink()
    if changes:
        print(f"Prepared {len(changes)} workspace change(s).", flush=True)


def authenticate():
    for tool in ("git", "gh"):
        if not shutil.which(tool):
            raise Failure(f"Install {tool} and make it available on PATH.")
    token = command(["gh", "auth", "token", "--user", USER], cwd=ROOT, attempts=1)
    if not token:
        raise Failure(f"Sign in with gh auth login and select {USER}.")
    ENV["GH_TOKEN"] = token
    login = gh("api", "user", "--jq", ".login")
    if login.lower() != USER.lower():
        raise Failure(f"Expected {USER}, authenticated as {login}.")
    if not (CHECKOUT / ".git").exists():
        gh("repo", "clone", REPO, str(CHECKOUT))
    remote = git("remote", "get-url", "origin")
    if remote.lower().rstrip("/").removesuffix(".git") != f"https://github.com/{REPO}".lower():
        raise Failure(f"Unexpected release checkout origin: {remote}")
    if git("branch", "--show-current") != "main":
        raise Failure("The release checkout must be on main.")
    visibility = gh("repo", "view", REPO, "--json", "visibility", "--jq", ".visibility")
    if visibility not in ("PRIVATE", "PUBLIC"):
        raise Failure(f"Unexpected repository visibility: {visibility}.")


def git_network(*args):
    for attempt in range(3):
        try:
            return git("-c", "credential.https://github.com.helper=",
                       "-c", "credential.https://github.com.helper=!gh auth git-credential", *args)
        except Failure as exc:
            transient = re.search(r"timed out|timeout|connection|could not resolve|HTTP 5\d\d|"
                                  r"remote end hung up|early EOF", str(exc), re.I)
            if not transient or attempt == 2:
                raise
            print("GitHub connection interrupted. Retrying Git in 10s.", flush=True)
            time.sleep(10)


def find_run(workflow, sha):
    for attempt in range(12):
        rows = json.loads(gh("run", "list", "--repo", REPO, "--workflow", workflow,
                             "--commit", sha, "--limit", "10",
                             "--json", "databaseId,number,headSha,status,conclusion,url,createdAt"))
        matches = [r for r in rows if r["headSha"] == sha]
        if matches:
            return matches[0]
        if attempt == 5:
            print(f"Dispatching {workflow} for main.", flush=True)
            gh("workflow", "run", workflow, "--repo", REPO, "--ref", "main", attempts=1)
        time.sleep(5)
    raise Failure(f"No {workflow} run appeared for {sha}.")


def successful_app_checks(sha):
    # These files do not affect the app or the iOS regression test's inputs.
    harmless = {".gitignore", "Build-Inkwell.cmd", "BUILD-AND-PUBLISH.md",
                "tools/build-and-publish.py", "REQUIREMENTS.md", "README.md",
                "SIDESTORE-SETUP.md", "SPECIFICATION-TOPICS.md",
                ".github/workflows/build-ipa.yml", ".github/workflows/build-ipa-verified.yml",
                ".github/workflows/native-codex.yml", ".github/workflows/package-device-ipa.yml"}
    runs = json.loads(gh("run", "list", "--repo", REPO, "--workflow", "notability-test.yml",
                         "--branch", "main", "--status", "success", "--limit", "30",
                         "--json", "databaseId,headSha,status,conclusion,url"))
    for run in runs:
        if run["status"] != "completed" or run["conclusion"] != "success":
            continue
        candidate = run["headSha"]
        if candidate == sha:
            return run
        try:
            changed = set(git("diff", "--name-only", candidate, sha, "--").splitlines())
        except Failure:
            continue
        if changed <= harmless:
            return run
    return None


def build_commit(head):
    # Documentation and this Windows launcher do not affect either build.
    # Reuse an existing run after a docs-only push instead of canceling it.
    runs = json.loads(gh("run", "list", "--repo", REPO, "--workflow", "build-ipa.yml",
                         "--branch", "main", "--limit", "10", "--json", "headSha,status,conclusion"))
    harmless = {".gitignore", "Build-Inkwell.cmd", "BUILD-AND-PUBLISH.md",
                "tools/build-and-publish.py", "REQUIREMENTS.md", "README.md",
                "SIDESTORE-SETUP.md", "SPECIFICATION-TOPICS.md",
                ".github/workflows/package-device-ipa.yml"}
    for run in runs:
        candidate = run["headSha"]
        if candidate == head:
            return head
        try:
            changed = set(git("diff", "--name-only", candidate, head, "--").splitlines())
            if changed <= harmless:
                if successful_app_checks(candidate):
                    print(f"Reusing the build for {candidate[:12]}; only documentation or launcher files changed.", flush=True)
                    return candidate
        except Failure:
            continue
    return head


def failure_details(run_id):
    parts = []
    try:
        jobs = json.loads(gh("api", f"repos/{REPO}/actions/runs/{run_id}/jobs?per_page=100"))
        for job in jobs.get("jobs", []):
            if job.get("conclusion") in ("failure", "cancelled", "timed_out"):
                check_id = job.get("check_run_url", "").split("/")[-1]
                if check_id.isdigit():
                    try:
                        annotations = json.loads(gh("api", f"repos/{REPO}/check-runs/{check_id}/annotations"))
                        parts.extend(a.get("message", "") for a in annotations)
                    except (Failure, ValueError):
                        pass
        try:
            parts.append(gh("run", "view", str(run_id), "--repo", REPO, "--log-failed", attempts=1))
        except Failure:
            pass
    except (Failure, ValueError):
        pass
    return "\n".join(parts) or "No job logs available."


def watch(workflow, sha, retry_failed=False):
    run = find_run(workflow, sha)
    for retry in range(3):
        run_id = run["databaseId"]
        print(f"Watching {workflow}: {run['url']}", flush=True)
        deadline = time.monotonic() + 4 * 60 * 60
        last = None
        while time.monotonic() < deadline:
            run = json.loads(gh("run", "view", str(run_id), "--repo", REPO,
                                "--json", "databaseId,number,headSha,status,conclusion,url"))
            if run["headSha"] != sha:
                raise Failure("Run commit changed unexpectedly.")
            if run["status"] != last:
                last = run["status"]
                print(f"  {last}", flush=True)
            if last == "completed":
                break
            time.sleep(20)
        else:
            raise Failure(f"Timed out watching {run['url']}. The GitHub run may still be active.")
        if run["conclusion"] == "success":
            return run
        details = failure_details(run_id)
        OUTPUT.mkdir(exist_ok=True)
        report = OUTPUT / f"failure-{run_id}.log"
        report.write_text(details, encoding="utf-8")
        capacity = any(x in details.lower() for x in
                       ("not acquired by runner", "capacity constraints", "runner failed to start",
                        "hosted runner", "infrastructure failure"))
        if retry_failed and retry == 0:
            print("Retrying the failed run as requested.", flush=True)
            gh("run", "rerun", str(run_id), "--repo", REPO, "--failed", attempts=1)
            time.sleep(10)
            continue
        if capacity and retry < 2:
            print("Hosted runner unavailable. Retrying the same commit in 30s. "
                  "The workflows use Intel Macs to avoid the known ARM queue.", flush=True)
            time.sleep(30)
            gh("run", "rerun", str(run_id), "--repo", REPO, "--failed", attempts=1)
            time.sleep(10)
            continue
        print("\n".join(line for line in details.splitlines()
                        if re.search(r"error:|failed|failure|billing|quota|runner", line, re.I))[:5000])
        raise Failure(f"{workflow} did not succeed. Details: {report}\n{run['url']}")
    raise Failure("Retry limit reached.")


def inspect_ipa(ipa, run, sha):
    with zipfile.ZipFile(ipa) as archive:
        bad = archive.testzip()
        if bad:
            raise Failure(f"Corrupt IPA member: {bad}")
        names = [n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(names) != 1:
            raise Failure("IPA does not contain exactly one app.")
        info = plistlib.loads(archive.read(names[0]))
    expected = f"3.1.{run['number']}"
    if (info.get("CFBundleShortVersionString") != expected
            or info.get("CFBundleIdentifier") != "com.inkwellnotes.app.igaxcy"
            or str(info.get("CFBundleVersion")) != str(1000 + run["number"])):
        raise Failure("IPA identity or version does not match the successful run.")
    notes = gh("release", "view", "latest-build", "--repo", REPO, "--json", "body", "--jq", ".body")
    if sha[:7] not in notes or expected not in notes:
        raise Failure("The latest-build release does not match this commit. No source was published.")
    return expected


def public_source(config, latest_revision=False):
    url = f"https://gist.githubusercontent.com/{config['owner']}/{config['gist']}/raw/source.json"
    if latest_revision:
        raw_url = gh("api", f"gists/{config['gist']}", "--jq", '.files["source.json"].raw_url')
        if not raw_url:
            raise Failure("The Gist is missing source.json.")
    else:
        raw_url = url
    for attempt in range(3):
        try:
            request = urllib.request.Request(raw_url + "?check=" + str(time.time_ns()),
                                             headers={"Cache-Control": "no-cache"})
            with urllib.request.urlopen(request, timeout=30) as response:
                return json.load(response), url
        except (OSError, ValueError) as exc:
            if attempt == 2:
                raise Failure(f"Cannot read the public SideStore source: {exc}") from exc
            time.sleep(5 * (attempt + 1))


def download_digest(url):
    digest = hashlib.sha256()
    size = 0
    with urllib.request.urlopen(url, timeout=60) as response:
        while chunk := response.read(1024 * 1024):
            digest.update(chunk)
            size += len(chunk)
            if size > 500_000_000:
                raise Failure("Published IPA exceeds the expected size limit.")
    return digest.hexdigest(), size


def version_tuple(version):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version):
        raise Failure(f"Unexpected version: {version}")
    return tuple(map(int, version.split(".")))


def publish(ipa, version):
    config = json.loads((CHECKOUT / "tools" / "update-source.json").read_text(encoding="utf-8"))
    listing, url = public_source(config, latest_revision=True)
    app = next((a for a in listing.get("apps", []) if a.get("bundleIdentifier") ==
                "com.inkwellnotes.app.igaxcy"), None)
    if not app:
        raise Failure("The existing SideStore source does not contain the expected app.")
    previous = app["versions"][0]["version"]
    if version_tuple(previous) > version_tuple(version):
        raise Failure(f"SideStore already has newer version {previous}. Publication stopped.")
    digest = hashlib.sha256()
    with ipa.open("rb") as file:
        while chunk := file.read(1024 * 1024):
            digest.update(chunk)
    expected = (digest.hexdigest(), ipa.stat().st_size)
    if previous != version or download_digest(app["versions"][0]["downloadURL"]) != expected:
        print(f"Publishing verified Inkwell {version} to the existing SideStore source.", flush=True)
        command([sys.executable, str(CHECKOUT / "tools" / "publish-update.py"), str(ipa),
                 f"Inkwell {version}"], capture=False)
    deadline = time.monotonic() + 6 * 60
    while True:
        listing, _ = public_source(config)
        app = next((a for a in listing.get("apps", []) if a.get("bundleIdentifier") ==
                    "com.inkwellnotes.app.igaxcy"), None)
        if app and app["versions"][0]["version"] == version:
            if download_digest(app["versions"][0]["downloadURL"]) == expected:
                print(f"SideStore source: {url}", flush=True)
                return
        if time.monotonic() >= deadline:
            raise Failure("The permanent SideStore URL still serves an older listing. "
                          "GitHub caches the source. Run the command again to recheck.")
        print("Waiting for GitHub to refresh the public SideStore source.", flush=True)
        time.sleep(30)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--init-baseline", action="store_true", help="Record existing workspace differences without uploading")
    parser.add_argument("--checkout-only", action="store_true", help="Publish edits made directly in release-work-toolbar")
    parser.add_argument("--retry", action="store_true", help="Retry a failed GitHub run once after fixing an external problem")
    args = parser.parse_args()
    if args.init_baseline:
        if STATE.exists():
            raise Failure("Baseline already exists; it was left unchanged.")
        if not (CHECKOUT / ".git").exists():
            authenticate()
        save_state(snapshot(ROOT), snapshot(CHECKOUT))
        print("Baseline recorded. No files uploaded.")
        return
    authenticate()
    # Do not include an unrelated staged change in the release commit.
    if git("diff", "--cached", "--name-only"):
        raise Failure("The release checkout already has staged files. Commit or unstage them first.")
    git_network("fetch", "origin", "main")
    git("merge", "--ff-only", "origin/main")
    sync_workspace(args.checkout_only)
    git("add", "--", *SCOPE)
    staged = git("diff", "--cached", "--name-only")
    if staged:
        print("Committing release changes.", flush=True)
        git("-c", "user.name=Inkwell builds", "-c", "user.email=builds@inkwell.invalid",
            "commit", "-m", "Update Inkwell from Windows")
    sha = git("rev-parse", "HEAD")
    git_network("push", "origin", "HEAD:main")
    if not args.checkout_only:
        save_state(snapshot(ROOT), snapshot(CHECKOUT))
    else:
        if STATE.exists():
            state = json.loads(STATE.read_text(encoding="utf-8"))
            save_state(state["root"], snapshot(CHECKOUT))
    sha = build_commit(sha)
    build = watch("build-ipa.yml", sha, args.retry)
    checks = successful_app_checks(sha)
    if checks:
        print(f"Reusing passing app checks for identical app and test inputs: {checks['url']}", flush=True)
    else:
        watch("notability-test.yml", sha, args.retry)
    OUTPUT.mkdir(exist_ok=True)
    folder = OUTPUT / f"{build['number']}-{sha[:12]}"
    folder.mkdir(exist_ok=True)
    gh("release", "download", "latest-build", "--repo", REPO, "--pattern", "Inkwell.ipa",
       "--dir", str(folder), "--clobber")
    ipa = folder / "Inkwell.ipa"
    version = inspect_ipa(ipa, build, sha)
    publish(ipa, version)
    shutil.copyfile(ipa, ROOT / "Inkwell.ipa")
    print(f"Saved {ROOT / 'Inkwell.ipa'}")
    print("Refresh the source in SideStore, then update Inkwell.")


if __name__ == "__main__":
    try:
        with release_lock():
            main()
    except (Failure, OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
        print(f"\nStopped: {exc}", file=sys.stderr)
        print("The script never force-pushes the app repository. Check the message above before retrying.",
              file=sys.stderr)
        sys.exit(1)
