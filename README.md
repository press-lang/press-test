# press-test

Full end-to-end test suite for [press](https://github.com/jason1015-coder/press):
one playable-in-spirit **Pong game per supported language**, each stealing
that language's own graphical library, all built with the latest
compiler + `rho` binaries from the latest successful `press` workflow run
(auto-detected via the GitHub API).

## Layout

```text
press-test/
  .github/workflows/test.yml   CI: fetch toolchain -> build all pongs -> run all pongs
  scripts/
    fetch-press-binaries.sh     auto-detect latest successful press build, download presslang+rho
    vendor-press-sources.sh     vendor press shims/+runtime/+ecosystems snapshot for that commit
    build-all.sh                rho build every pong/<lang> (strict)
    run-all.sh                  run every built pong headless, check the ok-marker (strict)
  tests/
    test_all.py                 full suite: coverage vs registry, build, run, report PASS/SKIP/FAIL
    graphics_libs.json          canonical language -> graphical library map
  pong/
    python/pressSRC/main.pressl
    javascript/pressSRC/main.pressl
    ...                         one dir per primary ecosystem key (22 total)
  .toolchain/                   fetched presslang+rho (gitignored)
  shims/+runtime/+ecosystems/   vendored press snapshot rho compiles against (gitignored)
```

## Supported languages (22)

Primary registry keys from `press/ecosystems/*.toml`:

| pong dir | language key | graphical library stolen |
|---|---|---|
| `python` | `python` | `pygame` |
| `python-binary` | `python-binary` | `pygame` |
| `python-wheel` | `python-wheel` | `pygame` |
| `javascript` | `javascript` | `canvas` |
| `typescript` | `typescript` | `canvas` |
| `rust` | `rust` | `sdl2` |
| `go` | `go` | `github.com/veandco/go-sdl2` |
| `c` | `c` | `SDL2` |
| `cpp` | `cpp` | `SDL2` |
| `swift` | `swift` | `SDL2` |
| `php` | `php` | `ext-sdl` |
| `java` | `java` | `javax.swing` |
| `ruby` | `ruby` | `gosu` |
| `lua` | `lua` | `love` |
| `scala` | `scala` | `scalafx` |
| `kotlin` | `kotlin` | `lwjgl` |
| `fsharp` | `fsharp` | `SDL2-CS` |
| `f` | `f` | `sdl2` |
| `csharp` | `csharp` | `MonoGame.Framework` |
| `custom` | `custom` | `pong-graphics` |
| `wasm` | `wasm` | `sdl2` |
| `worker` | `worker` | `sdl2` |

Every `main.pressl` steals its row's library with a `"true"` no-op install
command, so `rho build` exercises the full pipeline
(scan -> `rho.list` -> sandbox install -> LLVM build -> link) without hitting
the network. The library *name* is still the language's real graphics
library, and each game makes an explicit `print(...)@<lang>` foreign call
through it. Set `PRESS_TEST_REAL_INSTALL=1` to drop the `"true"` override
and perform real package-manager installs (slow, needs network + SDL dev
libraries; for nightly runs).

## Pong design

Each game is pure-press game logic (screen/paddle/ball helpers, paddle
movement, wall bounces, an 8-frame simulated rally) plus foreign calls for
observable output. It ends with a marker string literal:

```pressl
steal( pygame @ python "true" )
def screen_w()(640)
...
print("Press Pong on Python")@python
play_rally(320, 240, 6, 4, 20, 200, 8)
"pong-python-ok"
```

The compiled binary prints every top-level value, so a successful headless
run contains `String("pong-<lang>-ok")` on stdout and exits `0`.
Graphics calls that need a display are never made on the run path; CI also
sets `SDL_VIDEODRIVER=dummy` for the projects whose real install path would
open a window.

## Toolchain auto-detection

`scripts/fetch-press-binaries.sh` needs no manual version:

1. reads the press repo (`PRESS_REPO`, default `jason1015-coder/press`,
   or a sibling `../press` checkout),
2. finds the `Build compiler + rho` workflow (`build-compiler-rho.yml`) via
   `GET /repos/{repo}/actions/workflows`,
3. picks the newest `completed` + `success` run on `main`/`master`,
4. downloads the `press-binaries-ubuntu-latest` artifact
   (`presslang`, `rho`, `libpressui.a`, `press-binaries.commit`),
5. verifies the `press-binaries.commit` stamp equals the run's `head_sha`,
6. falls back to `../press/target/release` or a from-source
   `cargo build --release` when the API is unreachable and a press checkout
   is present.

```bash
./scripts/fetch-press-binaries.sh          # -> .toolchain/{presslang,rho,libpressui.a}
./scripts/build-all.sh                     # rho build every pong
./scripts/run-all.sh                       # run every pong, check markers
python3 tests/test_all.py                  # full suite with PASS/SKIP/FAIL summary
```

``GITHUB_TOKEN` (or `GH_TOKEN`) is optional for the read-only API lookups
but **required to download the artifact zip** (GitHub returns 401 without
one; CI provides `secrets.GITHUB_TOKEN`). Without a token the script still
proves auto-detection (it resolves the run id + sha) and then falls back to
a sibling `../press` checkout: release binaries if present, else a
from-source `cargo build --release`. `PRESS_RHO`, `PRESS_TOOLCHAIN_DIR`,
`PRESS_REPO`, `PRESS_REF` override the defaults; see the script header.

`fetch-press-binaries.sh` also calls `vendor-press-sources.sh`, which places
the press source snapshot for the detected commit at
`shims/`, `runtime/`, `ecosystems/` (gitignored). `rho build` locates each
language's shim through ancestors of the project dir, so without this step
every shim-backed pong would fail with "shim source ... not found" in a
standalone checkout. The snapshot prefers the sibling `../press` checkout
when its HEAD matches, else downloads the commit tarball (public, no token).

## Result model

- `PASS` — `rho build` exited 0, `./press` exited 0, stdout contained the
  `pong-<lang>-ok` marker.
- `SKIP` — host is missing the language toolchain (`go`, `ruby`, `dotnet`,
  ...) or a shim's development files (`node` headers, `RUBY_CFLAGS`,
  `LUA_CFLAGS`, `JAVA_HOME`, `WASMTIME_CFLAGS`). This mirrors press's own
  convention: a shim whose development files are absent skips its tests
  rather than failing.
- `FAIL` — anything else (parse/codegen error, `rho build` error,
  missing marker).

## Adding a language

1. add `pong/<key>/pressSRC/main.pressl` stealing that ecosystem's graphics
   lib (copy any neighbour and change the `steal()` + `@lang` suffixes),
2. add the row to `tests/graphics_libs.json` and to the table above,
3. the coverage test fails until the new dir matches the registry key.
