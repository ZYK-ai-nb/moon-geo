"""Verify this project's module, remote and actual commit ownership offline."""
from pathlib import Path
import argparse
import re
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--for-write", action="store_true", help="also require the active Git author before committing or pushing")
args = parser.parse_args()
text = (root / "moon.mod").read_text(encoding="utf-8")
match = re.search(r'^name\s*=\s*"([^"]+)"', text, re.M)
if not match or match.group(1).startswith("OWNER/"):
    print("UNBOUND: module account is intentionally unset.")
    raise SystemExit(1)
owner = "ZYK-ai-nb"
repository = "https://github.com/ZYK-ai-nb/moon-geo"
if match.group(1) != f"{owner}/moon-geo":
    raise SystemExit("Unexpected module owner or project name.")
repo = re.search(r'^repository\s*=\s*"([^"]+)"', text, re.M)
if not repo or repo.group(1) != repository:
    raise SystemExit("Unexpected module repository.")


def git(*args):
    return subprocess.run(["git", "-C", str(root), *args], text=True, capture_output=True)


def expected_author(name, email):
    return name == owner and re.fullmatch(r"(?:\d+\+)?ZYK-ai-nb@users\.noreply\.github\.com", email) is not None


if args.for_write and not (root / ".git").exists():
    raise SystemExit("Write checks require the actual Git checkout.")

if (root / ".git").exists():
    remote = git("remote", "get-url", "origin")
    normalized = remote.stdout.strip().removesuffix(".git").replace("git@github.com:", "https://github.com/")
    if remote.returncode or normalized != repository:
        raise SystemExit("Unexpected origin; do not push this checkout.")
    name, email = git("config", "user.name"), git("config", "user.email")
    if args.for_write:
        if git("remote", "get-url", "--push", "--all", "origin").stdout.splitlines() != [repository + ".git"]:
            raise SystemExit("Unexpected push destination; check the project binding.")
        actual = "315433664+ZYK-ai-nb@users.noreply.github.com"
        if name.stdout.strip() != owner or email.stdout.strip() != actual:
            raise SystemExit("Unexpected configured Git author; do not commit.")
        for kind in ["GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"]:
            if not git("var", kind).stdout.startswith(f"{owner} <{actual}> "):
                raise SystemExit(f"Unexpected effective identity in {kind}; do not commit.")
    result = git("log", "--format=%an%x09%ae")
    if result.returncode == 0:
        authors = set(result.stdout.splitlines())
        if len(authors) != 1 or not all(expected_author(*a.split("\t")) for a in authors):
            raise SystemExit("Unexpected historical Git author identity.")
        print(f"Verified origin and actual commit identity: {owner}.")
    else:
        print("No commits yet; author-history verification pending.")
print(f"Identity metadata check passed: {match.group(1)}")
