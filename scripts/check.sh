#!/usr/bin/env bash
# Mechanical pre-handoff gate. Cheap on purpose: whitespace, Liquid Glass,
# owned patterns, concurrency escape hatches, private identifiers, TestFlight notes, internal IDs in unpushed commit messages, per-commit test caps, parity fixture hashes, unmapped Actual ports and
# known divergences, pbxproj membership, file-size signals, the privacy policy's Effective date, and reference-doc link integrity.
# Reports touched parity domains and test growth without failing on them. Does not build, test, or archive.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

status=0

# The oracle verifiers need node and the size report needs rg; a missing tool
# must fail the gate rather than silently skip or half-run.
for tool in rg node; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: required tool '$tool' not found on PATH." >&2
    exit 2
  fi
done

section() {
  printf '\n== %s ==\n' "$1"
}

section "Whitespace (git diff --check)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git diff --check || status=1
  git diff --cached --check || status=1
else
  echo "skip: not a git work tree"
fi

section "Liquid Glass"
"$ROOT/scripts/lint-liquid-glass.sh" || status=1

section "UIKit views"
"$ROOT/scripts/lint-uikit-views.sh" || status=1

section "Sheet detents"
"$ROOT/scripts/lint-sheet-detents.sh" || status=1

section "Server token header"
"$ROOT/scripts/lint-server-token-header.sh" || status=1

section "Date ownership"
"$ROOT/scripts/lint-date-ownership.sh" || status=1

section "Tombstone messages"
"$ROOT/scripts/lint-tombstone-messages.sh" || status=1

section "Central-type extension files"
"$ROOT/scripts/lint-central-type-extensions.sh" || status=1

section "Structure ownership"
"$ROOT/scripts/lint-structure-ownership.sh" || status=1

section "Owned patterns"
"$ROOT/scripts/lint-owned-patterns.sh" || status=1

section "Code citations in docs"
"$ROOT/scripts/lint-doc-citations.sh" || status=1

section "Privacy policy date"
"$ROOT/scripts/lint-privacy-date.sh" || status=1

section "Concurrency escape hatches"
"$ROOT/scripts/lint-concurrency-escape-hatches.sh" || status=1

section "Private identifiers"
"$ROOT/scripts/lint-private-patterns.sh" || status=1

section "TestFlight notes"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  note_range=""
  if git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' >/dev/null 2>&1; then
    if [[ "$(git rev-list --count '@{upstream}..HEAD')" -gt 0 ]]; then
      note_range='@{upstream}..HEAD'
    fi
  fi
  if [[ -z "$note_range" ]]; then
    if git rev-parse --verify HEAD^ >/dev/null 2>&1; then
      note_range='HEAD^!'
    fi
  fi
  if [[ -n "$note_range" ]] && git log --format='%B' "$note_range" | grep '^[[:space:]]*TestFlight-Note:' >/dev/null; then
    "$ROOT/scripts/lint-testflight-notes.sh" --range "$note_range" || status=1
  else
    echo "skip: no TestFlight-Note trailers in range"
  fi
else
  echo "skip: not a git work tree"
fi

section "Commit messages"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  "$ROOT/scripts/lint-commit-messages.sh" --unpushed || status=1
else
  echo "skip: not a git work tree"
fi

section "Test guards (unpushed commits)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  "$ROOT/scripts/lint-test-commits.sh" --unpushed || status=1
else
  echo "skip: not a git work tree"
fi

section "Parity oracle fixtures"
# Hash checks only; no oracle checkout or Xcode needed.
echo "pin: Actual $(node "$ROOT/scripts/parity/lib/oracle-pin.mjs" tag)"
"$ROOT/scripts/parity.sh" status >/dev/null || { "$ROOT/scripts/parity.sh" status; status=1; }
"$ROOT/scripts/parity.sh" verify-hashes || status=1

section "Known divergences"
"$ROOT/scripts/lint-known-divergences.sh" || status=1

section "Parity references"
"$ROOT/scripts/lint-parity-references.sh" || status=1

section "Parity domains touched (report only)"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  "$ROOT/scripts/parity.sh" touched || true
else
  echo "skip: not a git work tree"
fi

section "Test growth (report only)"
"$ROOT/scripts/lint-test-growth.sh" || true

section "Xcode synchronized groups"
# Sources are auto-registered: Actualist/, ActualistTests/, ActualistWidget/,
# ActualistWatch/ and ActualistWatchWidgets/ are file system synchronized root
# groups, so any file on disk is compiled without a pbxproj edit. The check only guards that the
# project still uses synchronized groups.
if grep -q 'PBXFileSystemSynchronizedRootGroup' Actualist.xcodeproj/project.pbxproj \
  && grep -q 'path = Actualist;' Actualist.xcodeproj/project.pbxproj \
  && grep -q 'path = ActualistTests;' Actualist.xcodeproj/project.pbxproj \
  && grep -q 'path = ActualistWidget;' Actualist.xcodeproj/project.pbxproj \
  && grep -q 'path = ActualistWatch;' Actualist.xcodeproj/project.pbxproj \
  && grep -q 'path = ActualistWatchWidgets;' Actualist.xcodeproj/project.pbxproj; then
  echo "Synchronized root groups present; Swift files auto-register."
else
  echo "error: project.pbxproj no longer uses synchronized root groups for Actualist/ActualistTests/ActualistWidget/ActualistWatch/ActualistWatchWidgets"
  status=1
fi

section "Touched Swift size"
size_exceptions_file="config/structure/large-file-exceptions.txt"
size_exceptions=()
if [[ -f "$size_exceptions_file" ]]; then
  # Each entry is `<path> <lines>`; scripts/lint-structure-ownership.sh
  # enforces the recorded length and stale entries.
  while read -r entry _; do
    [[ -z "$entry" || "$entry" == \#* ]] && continue
    size_exceptions+=("$entry")
  done < "$size_exceptions_file"
fi
is_size_exception() {
  local entry
  for entry in "${size_exceptions[@]+"${size_exceptions[@]}"}"; do
    [[ "$entry" == "$1" ]] && return 0
  done
  return 1
}
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  touched=()
  while IFS= read -r path; do
    [[ "$path" == *.swift ]] || continue
    [[ -f "$path" ]] || continue
    touched+=("$path")
  done < <({
    git diff --name-only HEAD
    git diff --cached --name-only
    git ls-files --others --exclude-standard
  } | sort -u)

  if [[ "${#touched[@]}" -eq 0 ]]; then
    echo "No touched Swift files."
  else
    wc -l "${touched[@]}"
    echo
    git diff --numstat HEAD || true
    for path in "${touched[@]}"; do
      lines="$(wc -l < "$path" | tr -d ' ')"
      if [[ "$lines" -ge 1000 && "$path" == Actualist/* ]] && is_size_exception "$path"; then
        echo "warning: $path is $lines lines; a listed exception in $size_exceptions_file."
      elif [[ "$lines" -ge 1000 && "$path" == Actualist/* ]]; then
        echo "error: $path is $lines lines; do not add production code to a file at or above 1,000."
        status=1
      elif [[ "$lines" -ge 800 ]]; then
        echo "warning: $path is $lines lines; review whether it now holds more than one responsibility; split only at a real seam."
      fi
    done
  fi
else
  echo "skip: not a git work tree"
fi

section "Reference plan links"
"$ROOT/scripts/lint-reference-links.sh" || status=1

section "Largest Swift files"
rg --files -0 Actualist -g '*.swift' | xargs -0 wc -l | sort -nr | sed -n '1,20p'

echo
if [[ "$status" -ne 0 ]]; then
  echo "check failed."
  exit 1
fi
echo "check passed."
