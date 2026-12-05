#!/usr/bin/env bash
# Build every pong/<lang> with the fetched rho binary.
# Usage: ./scripts/build-all.sh [--toolchain DIR] [lang ...]
# Exit 0 only if every requested pong builds; failures are listed at the end.
# Note: this is strict (any failure fails). The SKIP-aware full suite that
# tolerates missing host toolchains / shim dev files is tests/test_all.py.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLCHAIN="${1:-}"
if [ "$TOOLCHAIN" = "--toolchain" ]; then
  TOOLCHAIN="$2"; shift 2
fi
TOOLCHAIN="${TOOLCHAIN:-${PRESS_TOOLCHAIN_DIR:-$ROOT/.toolchain}}"
RHO="${PRESS_RHO:-$TOOLCHAIN/rho}"

if [ ! -x "$RHO" ]; then
  echo "error: rho not found at $RHO; run ./scripts/fetch-press-binaries.sh first" >&2
  exit 1
fi
export PATH="/usr/lib/llvm-21/bin:$PATH"

langs=()
if [ "$#" -gt 0 ]; then
  langs=("$@")
else
  for d in "$ROOT"/pong/*/; do
    [ -d "$d" ] || continue
    langs+=("$(basename "$d")")
  done
fi

pass=0; fail=0; failed=()
for lang in "${langs[@]}"; do
  dir="$ROOT/pong/$lang"
  [ -d "$dir" ] || { echo "SKIP $lang: no pong dir" >&2; continue; }
  echo "=== building pong/$lang ==="
  if ( cd "$dir" && "$RHO" build ); then
    echo "--- OK pong/$lang"
    pass=$((pass+1))
  else
    echo "--- FAIL pong/$lang" >&2
    fail=$((fail+1)); failed+=("$lang")
  fi
done

echo
echo "build-all: pass=$pass fail=$fail"
if [ "$fail" -gt 0 ]; then
  echo "failed: ${failed[*]}" >&2
  exit 1
fi
