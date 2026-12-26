#!/usr/bin/env bash
# PRIVACY.md carries one "Effective <Month D, YYYY>." line. It must not be
# earlier than the day its text last changed. The text is the file without
# that line and with whitespace runs collapsed, so a re-wrap or a new date alone
# is not a change. That day is the author date of the newest commit reachable
# from HEAD whose text matches the file while none of its parents' does, or
# today's date when the file has uncommitted text changes. A shallow clone
# cannot say, so only the line's format is checked there.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v python3 >/dev/null 2>&1; then
  echo "error: python3 is required for the privacy date lint but was not found on PATH." >&2
  exit 2
fi

python3 -I - "$ROOT_DIR" <<'PY'
import datetime
import re
import subprocess
import sys

root = sys.argv[1]
FILE = "PRIVACY.md"
MONTHS = ["January", "February", "March", "April", "May", "June", "July",
          "August", "September", "October", "November", "December"]
LINE = re.compile(r"Effective ([A-Z][a-z]+) (\d{1,2}), (\d{4})\.")


def fail(message):
    print(message)
    print("\nPrivacy date lint failed.\n", file=sys.stderr)
    sys.exit(1)


def git(*args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)


def normalize(text):
    lines = [line for line in text.splitlines() if not line.startswith("Effective")]
    return " ".join("\n".join(lines).split())


try:
    with open(f"{root}/{FILE}", encoding="utf-8") as handle:
        current = handle.read()
except OSError:
    fail(f"{FILE} is missing or unreadable.")

effective_lines = [line for line in current.splitlines() if line.startswith("Effective")]
if len(effective_lines) != 1:
    fail(f"{FILE} must have exactly one line starting with 'Effective', found {len(effective_lines)}.")
match = LINE.fullmatch(effective_lines[0])
effective = None
if match and match.group(1) in MONTHS:
    month, day, year = MONTHS.index(match.group(1)) + 1, int(match.group(2)), int(match.group(3))
    try:
        effective = datetime.date(year, month, day)
    except ValueError:
        pass
if effective is None:
    fail(f"{FILE} line '{effective_lines[0]}' is not 'Effective <Month D, YYYY>.' with a real date.")


def written(day):
    return f"Effective {MONTHS[day.month - 1]} {day.day}, {day.year}."


inside = git("rev-parse", "--is-inside-work-tree")
if inside.returncode != 0 or inside.stdout.strip() != "true":
    print("skip: not a git work tree; only the Effective line's format was checked")
    sys.exit(0)
if git("rev-parse", "--is-shallow-repository").stdout.strip() == "true":
    print("skip: shallow clone has no full history; only the Effective line's format was checked")
    sys.exit(0)

text = normalize(current)
introduced = None
origin = None
head = git("rev-parse", "--verify", "-q", "HEAD")
if head.returncode == 0:
    head_text = git("show", f"HEAD:{FILE}")
    if head_text.returncode == 0 and normalize(head_text.stdout) == text:
        cache = {}

        def text_at(commit):
            if commit not in cache:
                shown = git("show", f"{commit}:{FILE}")
                cache[commit] = normalize(shown.stdout) if shown.returncode == 0 else None
            return cache[commit]

        # --full-history lists each commit that changes the file from any
        # parent, and merges that differ from every parent.
        log = git("log", "--full-history", "--format=%H %as %P", "--", FILE)
        if log.returncode != 0:
            print(f"error: git log failed: {log.stderr.strip()}", file=sys.stderr)
            sys.exit(2)
        for entry in log.stdout.splitlines():
            commit, day, *parents = entry.split()
            if text_at(commit) == text and all(text_at(parent) != text for parent in parents):
                introduced = datetime.date.fromisoformat(day)
                origin = f"commit {commit[:8]}"
                break
if introduced is None:
    introduced = datetime.date.today()
    origin = "uncommitted"

if effective < introduced:
    fail(f"{FILE} says {written(effective)[:-1]} but its text last changed on "
         f"{introduced.isoformat()} ({origin}).\n"
         f"Write this line in {FILE}: {written(introduced)}")
print(f"ok: {written(effective)[:-1]} is not before the last text change ({introduced.isoformat()}, {origin})")
PY
