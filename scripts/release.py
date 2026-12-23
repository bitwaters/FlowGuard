"""Produce a minimal source archive and check the public release boundary."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
META = plistlib.loads((ROOT / "Info.plist").read_bytes())
VERSION = META["CFBundleShortVersionString"]
if META["FlowGuardChannel"] != "stable":
    VERSION += "-" + META["FlowGuardChannel"]
# Token prefixes are case-sensitive. Swift symbols can contain mixed-case
# substrings that resemble one. Bound the email search on long binary symbols.
BLOCK = re.compile(
    rb"/Use" rb"rs/[^/\s]+/|/private/var/" rb"folders/|/home/runner/" rb"work/|"
    rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----|"
    rb"(?-i:gh[pousr]_|github_pat_|sk-)[a-zA-Z0-9_-]{22,}|"
    rb"[\w.+-]{1,64}@[\w.-]{1,253}\.[a-z]{2,12}\b", re.I)
BUNDLE = {"MacOS/FlowGuardPreview", "Resources/LICENSE",
          "Resources/AppIcon.icns", "_CodeSignature/CodeResources", "Info.plist"}


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def scan(name, data):
    check(not BLOCK.search(data), "Review private content in " + name)
    # Join code units only inside UTF-16 text. Removing every NUL glues
    # unrelated Objective-C type encodings to the next string in the binary.
    for text in re.finditer(rb"(?:[\x20-\x7e]\x00){6,}", data):
        check(not BLOCK.search(text.group()[::2]), "Review embedded text in " + name)


def source():
    entries = (ROOT / "scripts/source.list").read_text().splitlines()
    check(entries == sorted(set(entries)), "Source list must be sorted and unique")
    for folder in ("Sources", "Tests", "UITests"):
        files = {str(f.relative_to(ROOT)) for f in (ROOT / folder).glob("*.swift")}
        check(files == {f for f in entries if f.startswith(folder + "/") and f.endswith(".swift")},
              "Update source.list for " + folder)
    if os.getenv("GITHUB_ACTIONS") == "true":
        tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT)
        check(set(tracked.decode().strip("\0").split("\0")) == set(entries),
              "Tracked files differ from approved public release list")
    result = {}
    for name in entries:
        p = ROOT / name
        check(not Path(name).is_absolute() and ".." not in p.parts and
              p.resolve() == p and p.is_file() and
              p.suffix.lower() in {".md", ".swift", ".h", ".png", ".sh", ".plist", ".py", ".list", ".yml"}
              or (name in {".gitignore", "LICENSE"} and p.is_file() and p.resolve() == p),
              "Unexpected release input " + name)
        data = p.read_bytes()
        scan(name, data)
        result[name] = data
    return result


def package(folder):
    inputs = source()
    name = "FlowGuard-" + VERSION
    archive = folder / (name + "-source.zip")
    with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED) as z:
        for item, data in inputs.items():
            info = zipfile.ZipInfo("FlowGuard/" + item)
            info.create_system = 3
            info.external_attr = (stat.S_IFREG | (0o755 if item == "build.sh" else 0o644)) << 16
            z.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED)
    prefix = "FlowGuard "+META["CFBundleShortVersionString"]+".app/Contents/"
    with zipfile.ZipFile(folder / (name + "-universal.zip")) as z:
        actual = [i.filename for i in z.infolist() if not i.is_dir()]
        check(sorted(actual) == sorted(prefix + p for p in BUNDLE), "Unexpected app content")
        for item in BUNDLE:
            data = z.read(prefix + item)
            scan(item, data)
            if item in {"Info.plist", "Resources/LICENSE"}:
                check(data == inputs[Path(item).name], "Mismatched package metadata")
    sha = "local"
    if (ROOT / ".git").exists():
        git = subprocess.run(["git", "rev-parse", "--verify", "HEAD"], cwd=ROOT,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        if not git.returncode and not subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT):
            sha = git.stdout.strip()
    if os.getenv("GITHUB_ACTIONS") == "true":
        check(re.fullmatch("[a-f0-9]{40}", sha) and sha == os.environ["GITHUB_SHA"],
              "Expected an unchanged checkout of the triggering commit")
    metadata = {"version": VERSION, "build": META["CFBundleVersion"], "commit": sha,
                "source_sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
                "architectures": ["arm64", "x86_64"], "signature": "adhoc", "notarized": False}
    (folder / "BUILD.json").write_text(json.dumps(metadata, indent=2) + "\n")
    (folder / "RELEASE.md").write_bytes(inputs["RELEASE.md"])
    print("Checked release contents and source archive", VERSION, sha)


if __name__ == "__main__":
    if len(sys.argv) == 1:
        print("Privacy checks passed for", len(source()), "source files")
    else:
        package(Path(sys.argv[1]))
