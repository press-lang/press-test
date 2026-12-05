#!/usr/bin/env bash
# Fetch compiler + rho binaries from a `Build compiler + rho` workflow run of
# the press repo.
#
#   Pinned (PRESS_RUN_ID set, as sent by press's build on each successful
#   push build): use exactly that run. Any branch/workflow file is accepted,
#   and local fallbacks are disabled so the tested binaries are provably the
#   ones that run produced.
#
#   Unpinned: auto-detect the newest successful run on main/master:
#     1. GET /repos/{owner}/{repo}/actions/workflows -> workflow id whose
#        path ends in `build-compiler-rho.yml` (name: "Build compiler + rho").
#     2. GET .../actions/workflows/{id}/runs?status=completed&per_page=20
#        -> newest run with conclusion == success on main/master
#        (PRESS_REF overrides the branch filter; empty = any branch).
#
#   Then, in both modes:
#     3. GET .../actions/runs/{run_id}/artifacts -> artifact named
#        press-binaries-ubuntu-latest (fallback: press-binaries-*) and
#        download its zip.
#     4. Unzip to $PRESS_TOOLCHAIN_DIR, chmod +x, verify
#        press-binaries.commit equals the run's head_sha.
#
# Fallbacks (unpinned only, in order): sibling ../press checkout release
# binaries, from-source cargo build of ../press, hard error otherwise.
#
# Env:
#   PRESS_RUN_ID         pin to this press run id (default: auto-detect)
#   PRESS_REPO           owner/repo (default: jason1015-coder/press)
#   PRESS_TOOLCHAIN_DIR  output dir (default: <press-test>/.toolchain)
#   PRESS_REF            branch filter, e.g. main (default: main/master only)
#   GITHUB_TOKEN|GH_TOKEN  optional, raises API rate limits; required to
#                          download artifacts
#   PRESS_LOCAL_OK=0     set to 0 to disable the local-checkout fallback
set -euo pipefail

REPO="${PRESS_REPO:-jason1015-coder/press}"
OUT="${PRESS_TOOLCHAIN_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.toolchain}"
REF_FILTER="${PRESS_REF:-}"
TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
API="https://api.github.com/repos/${REPO}"

mkdir -p "$OUT"

auth=()
if [ -n "$TOKEN" ]; then
  auth=(-H "Authorization: Bearer ${TOKEN}")
fi

api_get() {
  curl -fsSL --retry 3 "${auth[@]}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$1"
}

# A pinned run must be the binaries it produced, so never substitute a
# local build for it.
if [ -n "${PRESS_RUN_ID:-}" ]; then
  PRESS_LOCAL_OK=0
fi

# --- local fallback helper -------------------------------------------------
use_local_checkout() {
  local press_dir
  press_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../press" 2>/dev/null && pwd || true)"
  [ -n "$press_dir" ] || return 1
  if [ -x "$press_dir/target/release/presslang" ] && [ -x "$press_dir/target/release/rho" ]; then
    echo "using local checkout binaries: $press_dir/target/release" >&2
    cp -f "$press_dir/target/release/presslang" "$press_dir/target/release/rho" "$OUT/"
    [ -f "$press_dir/target/release/libpressui.a" ] && cp -f "$press_dir/target/release/libpressui.a" "$OUT/"
    chmod +x "$OUT/presslang" "$OUT/rho"
    return 0
  fi
  return 1
}

if [ -n "${PRESS_RUN_ID:-}" ]; then
  # --- 1-2 (pinned). resolve exactly this run ------------------------------
  echo "resolving pinned press run ${PRESS_RUN_ID} for ${REPO} ..." >&2
  run_fields="$(api_get "$API/actions/runs/${PRESS_RUN_ID}" | python3 -c '
import json, sys
run = json.load(sys.stdin)
if run.get("conclusion") == "success":
    print(run["id"], run.get("head_sha", ""), run.get("head_branch", "") or "")
')"
  if [ -z "$run_fields" ]; then
    echo "error: press run ${PRESS_RUN_ID} is missing or did not succeed" >&2
    exit 1
  fi
else
  # --- 1. find the compiler workflow ---------------------------------------
  echo "resolving latest successful build for ${REPO} ..." >&2
  if ! workflows_json="$(api_get "$API/actions/workflows?per_page=100")"; then
    echo "warning: GitHub API unreachable; trying local checkout fallback" >&2
    if [ "${PRESS_LOCAL_OK:-1}" = "1" ] && use_local_checkout; then exit 0; fi
    echo "error: cannot reach GitHub API and no local press checkout with release binaries" >&2
    exit 1
  fi

  workflow_id="$(printf '%s' "$workflows_json" | python3 -c '
import json, sys
data = json.load(sys.stdin)
for wf in data.get("workflows", []):
    path = wf.get("path", "") or ""
    name = wf.get("name", "") or ""
    if path.endswith("build-compiler-rho.yml") or name == "Build compiler + rho":
        print(wf["id"])
        break
')"
  if [ -z "$workflow_id" ]; then
    echo "error: 'Build compiler + rho' workflow not found in ${REPO}" >&2
    printf '%s' "$workflows_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print([ (w.get('name'),w.get('path')) for w in d.get('workflows',[]) ])" >&2 || true
    if [ "${PRESS_LOCAL_OK:-1}" = "1" ] && use_local_checkout; then exit 0; fi
    exit 1
  fi

  # --- 2. newest successful completed run ----------------------------------
  runs_json="$(api_get "$API/actions/workflows/${workflow_id}/runs?status=completed&per_page=20")"
  # shellcheck disable=SC2086
  run_fields="$(printf '%s' "$runs_json" | REF_FILTER="$REF_FILTER" python3 -c '
import json, os, sys
data = json.load(sys.stdin)
raw = os.environ.get("REF_FILTER", "")
only = [r.strip() for r in raw.split(",") if r.strip()] if raw else ["main", "master"]
for run in data.get("workflow_runs", []):
    if run.get("conclusion") != "success":
        continue
    branch = run.get("head_branch", "") or ""
    if only and branch not in only:
        continue
    print(run["id"], run.get("head_sha", ""), branch)
    break
')"
  if [ -z "$run_fields" ]; then
    echo "error: no successful 'Build compiler + rho' run found on main/master for ${REPO}" >&2
    if [ "${PRESS_LOCAL_OK:-1}" = "1" ] && use_local_checkout; then exit 0; fi
    exit 1
  fi
fi
run_id="$(echo "$run_fields" | awk '{print $1}')"
head_sha="$(echo "$run_fields" | awk '{print $2}')"
head_branch="$(echo "$run_fields" | awk '{print $3}')"
echo "press run: id=${run_id} branch=${head_branch} sha=${head_sha}" >&2

# --- 3. locate the binaries artifact ---------------------------------------
artifacts_json="$(api_get "$API/actions/runs/${run_id}/artifacts?per_page=100")"
artifact="$(printf '%s' "$artifacts_json" | python3 -c '
import json, sys
data = json.load(sys.stdin)
arts = data.get("artifacts", [])
for a in arts:
    if a.get("name", "") == "press-binaries-ubuntu-latest":
        print(a["id"], a["name"], a["archive_download_url"])
        break
else:
    for a in arts:
        if not a.get("expired", False) and a.get("name", "").startswith("press-binaries"):
            print(a["id"], a["name"], a["archive_download_url"])
            break
')"
if [ -z "$artifact" ]; then
  echo "error: no press-binaries artifact on run ${run_id}" >&2
  printf '%s' "$artifacts_json" | python3 -c "import json,sys; d=json.load(sys.stdin); print([a.get('name') for a in d.get('artifacts',[])])" >&2 || true
  if [ "${PRESS_LOCAL_OK:-1}" = "1" ] && use_local_checkout; then exit 0; fi
  exit 1
fi
artifact_id="$(echo "$artifact" | awk '{print $1}')"
artifact_name="$(echo "$artifact" | awk '{print $2}')"
echo "downloading artifact '${artifact_name}' (id=${artifact_id}) ..." >&2

# Artifact zip downloads need an API token even for public repos (401
# without one). When the download fails, fall back to a sibling press
# checkout (release binaries, else a from-source cargo build) instead of
# dying: the run above still proves auto-detection works.
build_from_local_source() {
  local press_dir
  press_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../press" 2>/dev/null && pwd || true)"
  [ -n "$press_dir" ] || return 1
  echo "building compiler + rho from source: $press_dir" >&2
  ( cd "$press_dir" && LLVM_SYS_211_PREFIX="${LLVM_SYS_211_PREFIX:-/usr/lib/llvm-21}" cargo build --release --quiet ) || return 1
  cp -f "$press_dir/target/release/presslang" "$press_dir/target/release/rho" "$OUT/"
  [ -f "$press_dir/target/release/libpressui.a" ] && cp -f "$press_dir/target/release/libpressui.a" "$OUT/"
  chmod +x "$OUT/presslang" "$OUT/rho"
  return 0
}

tmpzip="$(mktemp /tmp/press-binaries-XXXXXX.zip)"
trap 'rm -f "$tmpzip"' EXIT
if curl -fsSL --retry 3 "${auth[@]}" \
  -H "Accept: application/vnd.github+json" \
  -o "$tmpzip" "$API/actions/artifacts/${artifact_id}/zip"; then
  unzip -o -q "$tmpzip" -d "$OUT"
  chmod +x "$OUT/presslang" "$OUT/rho"
else
  echo "warning: artifact download failed (artifacts need a GITHUB_TOKEN; set one to skip this fallback)" >&2
  if [ "${PRESS_LOCAL_OK:-1}" = "1" ] && { use_local_checkout || build_from_local_source; }; then
    ls -la "$OUT/presslang" "$OUT/rho" "$OUT/libpressui.a" >&2 || true
    "$OUT/rho" help >/dev/null
    echo "toolchain ready (local fallback): $OUT" >&2
    "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/vendor-press-sources.sh"
    exit 0
  fi
  echo "error: cannot download press binaries${PRESS_RUN_ID:+ for pinned run ${PRESS_RUN_ID}} and no local press build available" >&2
  exit 1
fi

# --- 4. verify the commit stamp --------------------------------------------
if [ -f "$OUT/press-binaries.commit" ]; then
  stamp="$(tr -d '[:space:]' < "$OUT/press-binaries.commit")"
  if [ -n "$head_sha" ] && [ "$stamp" != "$head_sha" ]; then
    echo "error: downloaded compiler was not built from this run (stamp ${stamp} != run sha ${head_sha}); refusing stale binaries" >&2
    exit 1
  fi
  echo "verified: press-binaries.commit == ${stamp}" >&2
else
  echo "warning: artifact has no press-binaries.commit stamp; skipping sha check" >&2
fi

ls -la "$OUT/presslang" "$OUT/rho" "$OUT/libpressui.a" >&2
"$OUT/rho" help >/dev/null
echo "toolchain ready: $OUT" >&2

# `rho build` compiles each language's shim from the press source tree,
# which a separate press-test checkout does not have. Vendor the snapshot
# for the detected commit so pong/<lang> finds shims/ via cwd ancestors.
"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/vendor-press-sources.sh" "$head_sha"
