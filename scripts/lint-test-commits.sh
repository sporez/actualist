#!/usr/bin/env bash
# Per-commit test guards: a net-test cap, a fixture cap and the oracle-overlap
# comment. See the header of scripts/lint-test-commits.mjs and AGENTS.md, Test Economy.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if ! command -v node >/dev/null 2>&1; then
  echo "error: required tool 'node' not found on PATH." >&2
  exit 2
fi
exec node "$ROOT/scripts/lint-test-commits.mjs" "$@"
