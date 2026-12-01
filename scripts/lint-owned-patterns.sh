#!/usr/bin/env bash
# Owned patterns (AGENTS.md, Reuse Before You Build, Canonical Owners). Each
# rule in config/structure/owned-patterns.toml names code that has one owner;
# today's copies are listed in config/structure/owned-pattern-baseline.txt,
# which only shrinks. A new copy, or a file whose count grew, fails.
#   scripts/lint-owned-patterns.sh           check against the baseline
#   scripts/lint-owned-patterns.sh current   print today's counts
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
RULES="config/structure/owned-patterns.toml"
BASELINE="config/structure/owned-pattern-baseline.txt"

if ! command -v rg >/dev/null 2>&1; then
  echo "error: ripgrep (rg) is required for the owned-pattern lint but was not found on PATH." >&2
  exit 2
fi
for file in "$RULES" "$BASELINE"; do
  [[ -f "$file" ]] || { echo "error: $file is missing." >&2; exit 2; }
done

case "${1:-check}" in
  check) exec python3 -I scripts/lib/owned_patterns.py check "$RULES" "$BASELINE" ;;
  current) exec python3 -I scripts/lib/owned_patterns.py current "$RULES" "$BASELINE" ;;
  *) echo "usage: $0 [check|current]" >&2; exit 2 ;;
esac
