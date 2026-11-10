"""Fail closed before reusing already-tested native/app sources during runner outages."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import urllib.request


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def api(path):
    return json.loads(run("gh", "api", path))


def date(value):
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))


repo = os.environ["GH_REPO"]
job_id = os.environ["NATIVE_JOB"]
checks_id = os.environ["CHECKS_RUN"]
version = os.environ["RELEASE_VERSION"]
assert re.fullmatch(r"\d+", job_id) and re.fullmatch(r"\d+", checks_id)
assert re.fullmatch(r"3\.1\.\d+", version)
assert api(f"repos/{repo}")["private"] is True
job = api(f"repos/{repo}/actions/jobs/{job_id}")
assert job["conclusion"] == "success" and job["name"] == "native / native"
steps = {step["name"]: step for step in job["steps"]}
for name in ["Exercise the native engine in the iOS simulator", "Save the native component (replace previous copy)", "Verify the archive"]:
    assert steps[name]["conclusion"] == "success", name
native_run = api(f"repos/{repo}/actions/runs/{job['run_id']}")
checks = api(f"repos/{repo}/actions/runs/{checks_id}")
assert checks["conclusion"] == "success" and checks["path"] == ".github/workflows/notability-test.yml"
assert native_run["path"] == ".github/workflows/build-ipa.yml"
# The completed checks must cover these exact sources, resources, compiler project,
# native wrapper/workflow, and both regression harnesses. Documentation/desktop-only
# commits may differ. A source change requires fresh checks instead of this fallback.
paths = ["Inkwell.swiftpm", "AppResources", "project.yml", "NativeCodex",
         ".github/workflows/native-codex.yml", ".github/workflows/notability-test.yml",
         "tools/native-codex-smoke", "tools/notability-test"]
for revision in {native_run["head_sha"], checks["head_sha"]}:
    run("git", "fetch", "--no-tags", "origin", revision)
    for path in paths:
        assert run("git", "rev-parse", f"{revision}:{path}") == run("git", "rev-parse", f"HEAD:{path}"), path
release = api(f"repos/{repo}/releases/tags/native-codex")
assets = {asset["name"]: asset for asset in release["assets"]}
published = steps["Save the native component (replace previous copy)"]
for name in ["InkwellCodex.xcframework.tar.gz", "native-codex.json"]:
    asset = assets[name]
    assert date(published["started_at"]) <= date(asset["created_at"]) <= date(asset["updated_at"]) <= date(published["completed_at"]), name
root = Path("proof-native")
root.mkdir(exist_ok=True)
run("gh", "release", "download", "native-codex", "--repo", repo, "--pattern", "InkwellCodex.xcframework.tar.gz",
    "--pattern", "native-codex.json", "--dir", str(root), "--clobber")
for name in assets.keys() & {"InkwellCodex.xcframework.tar.gz", "native-codex.json"}:
    assert assets[name]["digest"] == "sha256:" + hashlib.sha256((root / name).read_bytes()).hexdigest()
meta = json.loads((root / "native-codex.json").read_text())
digest = hashlib.sha256((root / "InkwellCodex.xcframework.tar.gz").read_bytes()).hexdigest()
assert meta["archiveSHA256"] == digest
assert meta["componentKey"] == os.environ["COMPONENT_KEY"]
assert meta["upstreamRevision"] == "be2951ea34f0d295ed0becf97079f92fa5f6950e"
with urllib.request.urlopen("https://gist.githubusercontent.com/SmartB3Con/2e3db10bb675dc614b18160b52364d4f/raw/source.json", timeout=30) as response:
    previous = json.load(response)["apps"][0]["versions"][0]
assert tuple(map(int, version.split("."))) > tuple(map(int, previous["version"].split(".")))
build = 1000 + int(version.split(".")[-1])
assert build > int(previous["buildVersion"])
with open(os.environ["GITHUB_OUTPUT"], "a") as output:
    output.write(f"archive_sha256={digest}\nversion={version}\nbuild_number={build}\n")
print("Verified unchanged app/native sources, completed runtime/regression checks, exact tested archive and increasing release version.")
