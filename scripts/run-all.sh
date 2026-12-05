#!/usr/bin/env bash
# Run every built pong/<lang>/press headless and check its ok-marker.
# Strict like build-all.sh; the SKIP-aware full suite is tests/test_all.py.
# SDL_VIDEODRIVER=dummy keeps window calls working without a display.
# Exit 0 only if every requested pong runs and prints its marker.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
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
  bin="$dir/press"
  marker="pong-${lang}-ok"
  if [ ! -x "$bin" ]; then
    echo "FAIL $lang: $bin missing (run build-all.sh first)" >&2
    fail=$((fail+1)); failed+=("$lang"); continue
  fi
  out="$(SDL_VIDEODRIVER=dummy PRESS_PONG_LIMIT_MS=500 PRESS_UI_HEADLESS=1 "$bin" 2>/dev/null || true)"
  if printf '%s' "$out" | grep -qF "$marker"; then
    echo "OK $lang: marker '$marker' found"
    pass=$((pass+1))
  else
    echo "FAIL $lang: marker '$marker' not in output:" >&2
    printf '%s\n' "$out" | head -n 5 >&2 || true
    fail=$((fail+1)); failed+=("$lang")
  fi
done

echo
echo "run-all: pass=$pass fail=$fail"
if [ "$fail" -gt 0 ]; then
  echo "failed: ${failed[*]}" >&2
  exit 1
fi
