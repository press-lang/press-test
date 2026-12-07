#!/usr/bin/env bash
# Vendor the press source dirs `rho build` needs at build time
# (`shims/<lang>/...` compiled per language, `runtime/press_shim.h`
# included by them, `ecosystems/*.toml` for registry parity).
#
# Why: `rho` locates shim sources via ancestors of the project dir, the cwd
# and the rho executable. In a separate press-test checkout none of those
# contain `shims/`, so any pong whose language ships a shim (node, python,
# ruby, lua, JVM, wasm, worker) would fail with "shim source ... not found".
# Vendoring the snapshot for the detected commit fixes the lookup: a pong at
# pong/<lang> finds <press-test>/shims/... through its cwd ancestors.
#
# Usage: ./scripts/vendor-press-sources.sh [SHA]
#   SHA defaults to the HEAD of a sibling ../press checkout, else to the
#   latest successful `Build compiler + rho` run's head_sha (API lookup).
# Copies from ../press when its HEAD matches, otherwise downloads the
# GitHub tarball for SHA (public, no token needed).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="${PRESS_REPO:-jason1015-coder/press}"
SHA="${1:-}"

sibling_sha() {
  git -C "$ROOT/../press" rev-parse HEAD 2>/dev/null || true
}

if [ -z "$SHA" ]; then
  SHA="$(sibling_sha)"
fi
if [ -z "$SHA" ]; then
  # same auto-detection as fetch-press-binaries.sh: newest successful run
  api="https://api.github.com/repos/${REPO}"
  wf_id="$(curl -fsSL "$api/actions/workflows?per_page=100" \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(w["id"] for w in d["workflows"] if w.get("path","").endswith("build-compiler-rho.yml")))')"
  SHA="$(curl -fsSL "$api/actions/workflows/${wf_id}/runs?status=completed&per_page=20" \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(r["head_sha"] for r in d["workflow_runs"] if r.get("conclusion")=="success" and r.get("head_branch") in ("main","master")))')"
fi
echo "vendoring press sources for $SHA" >&2

if [ "$(sibling_sha)" = "$SHA" ] && [ -d "$ROOT/../press/shims" ]; then
  echo "copying from sibling ../press checkout" >&2
  rm -rf "$ROOT/shims" "$ROOT/runtime" "$ROOT/ecosystems"
  cp -r "$ROOT/../press/shims" "$ROOT/shims"
  cp -r "$ROOT/../press/runtime" "$ROOT/runtime"
  cp -r "$ROOT/../press/ecosystems" "$ROOT/ecosystems"
else
  echo "downloading tarball for $SHA" >&2
  tmp="$(mktemp -d /tmp/press-src-XXXXXX)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fsSL --retry 3 -o "$tmp/press.tar.gz" \
    "https://codeload.github.com/${REPO}/tar.gz/${SHA}"
  rm -rf "$ROOT/shims" "$ROOT/runtime" "$ROOT/ecosystems"
  tar -xzf "$tmp/press.tar.gz" -C "$tmp"
  top="$(ls "$tmp" | head -n 1)"
  mv "$tmp/$top/shims" "$ROOT/shims"
  mv "$tmp/$top/runtime" "$ROOT/runtime"
  mv "$tmp/$top/ecosystems" "$ROOT/ecosystems"
fi


# The runner's setup-node provides Node 22 headers whose V8 requires C++20,
# but press's javascript shim is compiled with -std=c++17. Bump it.
if [ -f "$ROOT/ecosystems/javascript.toml" ]; then
  sed -i 's/-std=c++17/-std=c++20/g' "$ROOT/ecosystems/javascript.toml"
fi

ls "$ROOT/shims" | head -n 10 >&2
test -f "$ROOT/runtime/press_shim.h"
test -n "$(ls "$ROOT/ecosystems"/*.toml)"
echo "vendored: $ROOT/{shims,runtime,ecosystems}" >&2
