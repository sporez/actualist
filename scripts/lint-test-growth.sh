#!/usr/bin/env bash
# Reports how much test code the unpushed work adds (AGENTS.md, Test Economy).
# Report only: it never fails unless --strict is given.
#
# Compares the working tree with a base revision and prints one block: net
# @Test declarations (added, removed, parameterized), net test lines, store or
# database fixtures added to tests, and test lines per production line.
# Oracle replay files (*Oracle*) and fixtures are left out; they are harness
# code, not hand-written tests.
#
# Usage:
#   scripts/lint-test-growth.sh [--base REV | --since DATE] [--strict]
#
# The base is the branch's upstream; without one, the parent of the oldest
# commit no remote has (the same range as lint-commit-messages.sh --unpushed).
# --since takes anything `git log --since` does (30.days, 2026-11-01) and uses the
# last commit before that moment as the base. A plan phase is reported with
# --base <the commit before the phase began>. The per-commit caps are in
# scripts/lint-test-commits.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

base=""
since=""
strict=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) base="${2:-}"; [[ -n "$base" ]] || { echo "error: --base requires a value" >&2; exit 2; }; shift 2 ;;
    --since) since="${2:-}"; [[ -n "$since" ]] || { echo "error: --since requires a value" >&2; exit 2; }; shift 2 ;;
    --strict) strict=1; shift ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; exit 2 ;;
  esac
done

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "skip: not a git work tree"
  exit 0
fi

if [[ -n "$base" && -n "$since" ]]; then
  echo "error: use only one of --base and --since" >&2
  exit 2
fi
if [[ -n "$since" ]]; then
  base="$(git rev-list -1 --before="$since" HEAD || true)"
  # No commit that old: compare with the empty tree, so everything counts as added.
  [[ -n "$base" ]] || base="$(git hash-object -t tree /dev/null)"
fi

if [[ -z "$base" ]]; then
  if git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' >/dev/null 2>&1; then
    base="$(git merge-base HEAD '@{upstream}')"
  elif [[ -n "$(git remote)" ]]; then
    oldest="$(git rev-list HEAD --not --remotes | tail -1)"
    [[ -n "$oldest" ]] && base="$(git rev-parse "$oldest^" 2>/dev/null || true)"
  fi
  [[ -n "$base" ]] || base="$(git rev-parse HEAD)"
fi

tests=(ActualistTests ':!*Oracle*' ':!*/Fixtures/*' ':!*.json')
prod=(Actualist ActualistWidget ActualistWatch ActualistWatchWidgets ':!*.json')

# Fixture-building lines come from config/structure/test-fixture-builders.txt.
fixture_pattern="$(grep -v -e '^#' -e '^[[:space:]]*$' config/structure/test-fixture-builders.txt | paste -sd'|' -)"

# Lines opened by a diff hunk (-U0): count added/removed @Test declarations, the
# parameterized ones, and fixture-building lines added.
read -r added removed param builds < <(
  git diff -U0 "$base" -- "${tests[@]}" | FIXTURE_PATTERN="$fixture_pattern" awk '
    /^\+\+\+|^---/ { next }
    /^\+[[:space:]]*@Test/ { added++; if ($0 ~ /arguments:/) param++ }
    /^-[[:space:]]*@Test/ { removed++ }
    /^\+/ && !/func make/ && $0 ~ ENVIRON["FIXTURE_PATTERN"] { builds++ }
    END { print added+0, removed+0, param+0, builds+0 }'
)
read -r test_added test_deleted < <(
  git diff --numstat "$base" -- "${tests[@]}" | awk '$1 ~ /^[0-9]+$/ { a += $1; d += $2 } END { print a+0, d+0 }'
)
read -r prod_added prod_deleted < <(
  git diff --numstat "$base" -- "${prod[@]}" | awk '$1 ~ /^[0-9]+$/ { a += $1; d += $2 } END { print a+0, d+0 }'
)

net_tests=$((added - removed))
net_lines=$((test_added - test_deleted))
net_prod=$((prod_added - prod_deleted))
floor=$(( net_prod > 30 ? net_prod : 30 ))
ratio="$(awk -v a="$net_lines" -v b="$floor" 'BEGIN { printf "%.1f", a / b }')"

printf 'tests: +%d @Test (+%d parameterized), -%d removed, net %+d; lines +%d/-%d (net %+d) vs production net %+d (%sx); fixture-building lines added: %d\n' \
  "$added" "$param" "$removed" "$net_tests" "$test_added" "$test_deleted" "$net_lines" "$net_prod" "$ratio" "$builds"
echo "base: $(git rev-parse --short "$base")${since:+ (last commit before $since)}"

warn=()
(( net_tests > 10 )) && warn+=("net @Test > +10")
(( net_lines > 400 )) && warn+=("net test lines > +400")
if (( net_lines > 100 )) && awk -v r="$ratio" 'BEGIN { exit !(r > 2.0) }'; then
  warn+=("test/production ratio > 2.0")
fi
(( builds > 3 )) && warn+=("more than 3 store or database fixtures added")

if (( ${#warn[@]} > 0 )); then
  printf 'WARN (Test Economy): %s\n' "$(IFS=';'; echo "${warn[*]}")"
  echo "Check that no added test repeats an oracle case, and parameterize near-copies."
  (( strict == 1 )) && exit 1
fi
exit 0
