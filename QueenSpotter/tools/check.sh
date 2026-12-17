#!/usr/bin/env bash
# Every check that runs without a Mac, the same ones CI runs on Linux:
# app wiring and syntax, the Core package with warnings as errors, the prompt mirror and
# the evaluation harness. Spends nothing.
#
#   tools/check.sh            all of it
#   tools/check.sh --quick    skip the Swift tests (they take about two minutes)
#
# Set SWIFT_BIN to the toolchain's bin folder when swift is not on the PATH.
# The screens import Apple frameworks, so only their syntax is checked here;
# their types are checked by the Mac build in CI.
set -euo pipefail
cd "$(dirname "$0")/.."

quick=false
case "${1:-}" in
  "") ;;
  --quick) quick=true ;;
  *) echo "usage: tools/check.sh [--quick]" >&2; exit 2 ;;
esac

if [[ -n "${SWIFT_BIN:-}" ]]; then PATH="$SWIFT_BIN:$PATH"; fi
if ! command -v swift >/dev/null; then
  found=$(ls -d "$HOME"/.local/swift/*/usr/bin 2>/dev/null | sort -V | tail -1 || true)
  [[ -n "$found" ]] || { echo "swift not found: put it on the PATH or set SWIFT_BIN" >&2; exit 1; }
  PATH="$found:$PATH"
fi

echo "== App wiring"
python3 tools/lint_app.py

echo "== App syntax"
find App -name '*.swift' -print0 | xargs -0 swiftc -parse

echo "== Core"
if $quick; then
  (cd Core && swift build --build-tests -Xswiftc -warnings-as-errors)
else
  (cd Core && QUEEN_REQUIRE_MIRROR=1 swift test -Xswiftc -warnings-as-errors)
fi

echo "== Evaluation harness"
(cd eval && uv run pytest -q)

echo "All checks passed."
