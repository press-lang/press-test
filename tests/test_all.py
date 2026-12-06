#!/usr/bin/env python3
"""Full press-test suite: one pong per supported language.

Stages per language <lang> (primary registry key):
  1. coverage: pong/<lang>/pressSRC/main.pressl exists and contains
     steal( <graphics-lib> @ <lang> ) for the mapped library.
  2. build: `rho build` in pong/<lang> exits 0 and produces ./press.
  3. run: ./press exits 0 headless and prints `pong-<lang>-ok`.

Results: PASS / SKIP / FAIL. SKIP mirrors press's own convention (a shim
whose development files are absent skips rather than fails) and covers
missing language toolchains on the host. Real FAILs exit nonzero.

Usage:
  python3 tests/test_all.py [--toolchain DIR] [--rho PATH] [lang ...]
Env: PRESS_TOOLCHAIN_DIR, PRESS_RHO, PRESS_TEST_REAL_INSTALL=1,
     PRESS_REPO (registry lookup for coverage), GITHUB_TOKEN (unused here).
"""
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PONG_ROOT = os.path.join(ROOT, "pong")
GRAPHICS_JSON = os.path.join(ROOT, "tests", "graphics_libs.json")

# Registry keys intentionally not exercised by press-test. (Empty after dropping
# `scala` and F# (`f`, `fsharp`) from the press registry.)
EXCLUDED_LANGS = set()

# Languages whose rho build compiles a shim that needs extra dev files.
# Missing entries here mean "skip the pong", not "fail the suite".
SHIM_PREREQS = {
    # getter -> list of (kind, detail, hint)
    "javascript": [("dir", "/usr/include/node", "node headers (/usr/include/node)")],
    "ruby": [("env", "RUBY_CFLAGS", "Ruby dev files (RUBY_CFLAGS)")],
    "lua": [("env", "LUA_CFLAGS", "Lua dev files (LUA_CFLAGS)")],
    "java": [("javahome", None, "a JDK with JNI headers (JAVA_HOME)")],
    "kotlin": [("javahome", None, "a JDK with JNI headers (JAVA_HOME)")],
    "wasm": [("env", "WASMTIME_CFLAGS", "wasmtime C API (WASMTIME_CFLAGS)")],
}

# `tool` checks mirrored from press/ecosystems/*.toml (sh -c fragments).
# Languages without a tool entry (java/kotlin share the JVM shim,
# custom/wasm/worker are header-only) have None -> no gate.
TOOL_CHECKS = {
    "python": "python3 -m pip --version",
    "python-binary": "python3 -m pip --version",
    "python-wheel": "python3 -m pip --version",
    "javascript": "npm --version",
    "typescript": "npm --version",
    "rust": "cargo --version",
    "go": "go version",
    "c": "which cc || which clang",
    "cpp": "which g++ || which clang++",
    "swift": "which swift",
    "php": "which composer",
    "ruby": "ruby --version",
    "lua": "lua -v",
    "csharp": "which dotnet",
    "java": None,
    "kotlin": "which kotlinc",
    "custom": None,
    "wasm": None,
    "worker": None,
}


def sh_ok(fragment):
    try:
        r = subprocess.run(["sh", "-c", fragment],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return r.returncode == 0
    except OSError:
        return False


def valid_java_home(path):
    return (os.path.isfile(os.path.join(path, "include", "jni.h"))
            and os.path.isfile(os.path.join(path, "lib", "server", "libjvm.so")))


def detect_java_home():
    env = os.environ.get("JAVA_HOME", "")
    if env and valid_java_home(env):
        return env
    for base in ("/usr/lib/jvm", "/opt"):
        if not os.path.isdir(base):
            continue
        try:
            cands = sorted(os.listdir(base))
        except OSError:
            continue
        for c in cands:
            p = os.path.join(base, c)
            if os.path.isdir(p) and valid_java_home(p):
                return p
    javac = shutil.which("javac")
    if javac:
        real = os.path.realpath(javac)
        home = os.path.dirname(os.path.dirname(real))
        if valid_java_home(home):
            return home
    return None


def shim_missing(lang):
    for kind, detail, hint in SHIM_PREREQS.get(lang, []):
        if kind == "dir" and not os.path.isdir(detail):
            return hint
        if kind == "env" and not os.environ.get(detail):
            # accept a system path even without the env flag
            if detail == "RUBY_CFLAGS" and os.path.isdir("/usr/include/ruby"):
                continue
            if detail == "LUA_CFLAGS" and any(
                    os.path.exists(p) for p in ("/usr/include/lua5.4", "/usr/include/lua")):
                continue
            return hint
        if kind == "javahome" and not detect_java_home():
            return hint
    return None


def toolchain_missing(lang):
    check = TOOL_CHECKS.get(lang)
    if check is None:
        return None
    if not sh_ok(check):
        return "toolchain check failed: `%s`" % check
    return None


def supported(keys):
    return [k for k in keys if k not in EXCLUDED_LANGS]


def registry_keys():
    """Primary ecosystem keys: sibling press checkout, else graphics map."""
    eco = os.path.join(ROOT, "..", "press", "ecosystems")
    keys = []
    if os.path.isdir(eco):
        for fn in sorted(os.listdir(eco)):
            if fn.endswith(".toml"):
                keys.append(fn[:-len(".toml")])
        if keys:
            return supported(keys)
    # fallback: ask the press GitHub repo for its ecosystems/ listing
    repo = os.environ.get("PRESS_REPO", "jason1015-coder/press")
    try:
        url = ("https://api.github.com/repos/%s/contents/ecosystems?ref=main"
               % repo)
        req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json"})
        tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
        if tok:
            req.add_header("Authorization", "Bearer " + tok)
        with urllib.request.urlopen(req, timeout=20) as fh:
            data = json.load(fh)
        names = supported(sorted(e["name"][:-4] for e in data
                                 if e.get("name", "").endswith(".toml")))
        if names:
            return names
    except Exception:
        pass
    with open(GRAPHICS_JSON) as fh:
        return sorted(json.load(fh).keys())


def check_source(lang, lib):
    path = os.path.join(PONG_ROOT, lang, "pressSRC", "main.pressl")
    if not os.path.isfile(path):
        return "missing %s" % path
    with open(path) as fh:
        text = fh.read()
    m = re.search(r"steal\s*\(\s*(?P<lib>[^@]+?)\s*@\s*(?P<lang>[A-Za-z0-9_.\-]+)",
                  text)
    if not m:
        return "no steal( lib @ lang ) form found"
    if m.group("lang") != lang:
        return "steal targets @%s, expected @%s" % (m.group("lang"), lang)
    if m.group("lib").strip() != lib:
        return "steal library '%s', expected '%s'" % (m.group("lib").strip(), lib)
    if ("@%s" % lang) not in text:
        return "no @%s foreign call found" % lang
    if ("pong-%s-ok" % lang) not in text:
        return "missing pong-%s-ok marker literal" % lang
    # balanced parens outside strings/comments (same rule as press's parser)
    depth = 0
    in_str = False
    esc = False
    for line in text.splitlines():
        s = line.strip()
        if not in_str and (not s or s.startswith("#")):
            continue
        for ch in line:
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
                continue
            if ch == '"':
                in_str = True
            elif ch == "#":
                break
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth < 0:
                    return "unbalanced parens"
    if depth != 0 or in_str:
        return "unbalanced parens/strings"
    return None


def run(cmd, cwd, env_extra=None):
    env = dict(os.environ)
    env.update(env_extra or {})
    try:
        p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True, timeout=600, env=env)
        return p.returncode, p.stdout
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        return 124, out + "\n[TIMEOUT]"
    except OSError as e:
        return 127, str(e)


def main(argv):
    toolchain = os.environ.get("PRESS_TOOLCHAIN_DIR", os.path.join(ROOT, ".toolchain"))
    rho = os.environ.get("PRESS_RHO", os.path.join(toolchain, "rho"))
    rest = list(argv)
    if rest[:1] == ["--toolchain"]:
        toolchain = rest[1]
        rho = os.path.join(toolchain, "rho")
        rest = rest[2:]
    if rest[:1] == ["--rho"]:
        rho = rest[1]
        rest = rest[2:]

    if rest[:1] in (["-h"], ["--help"]):
        print(__doc__)
        return 0
    with open(GRAPHICS_JSON) as fh:
        graphics = json.load(fh)
    expected = registry_keys()
    langs = rest or expected

    print("press-test: %d pong(s); rho=%s" % (len(langs), rho))
    results = []  # (lang, status, detail)
    rho_ok = os.path.isfile(rho) and os.access(rho, os.X_OK)
    if not rho_ok:
        print("FATAL: rho not found at %s; run scripts/fetch-press-binaries.sh first" % rho)
        return 2

    for lang in langs:
        lib = graphics.get(lang)
        if lib is None:
            results.append((lang, "FAIL", "no graphics lib mapped in tests/graphics_libs.json"))
            continue
        err = check_source(lang, lib)
        if err:
            results.append((lang, "FAIL", "coverage: " + err))
            continue
        skip = toolchain_missing(lang) or shim_missing(lang)
        if skip:
            results.append((lang, "SKIP", skip))
            continue
        d = os.path.join(PONG_ROOT, lang)
        code, out = run([rho, "build"], cwd=d)
        if code != 0 or not os.path.isfile(os.path.join(d, "press")):
            tail = "\n".join(out.splitlines()[-15:])
            # Only a genuinely missing toolchain/shim dev file should SKIP; a
            # failed `rho build` is a real failure and must not be hidden.
            if "toolchain is missing" in out or "is still missing" in out:
                results.append((lang, "SKIP", "rho reports missing toolchain"))
            elif "shim" in out.lower() and "not found" in out.lower() and \
                    "failed to compile" not in out.lower():
                results.append((lang, "SKIP", "shim dev files missing:\n" + tail))
            else:
                results.append((lang, "FAIL", "rho build exit %d:\n%s" % (code, tail)))
            continue
        marker = "pong-%s-ok" % lang
        code, out = run(["./press"], cwd=d, env_extra={
            "SDL_VIDEODRIVER": "dummy",
            "PRESS_PONG_LIMIT_MS": "500",
            "PRESS_UI_HEADLESS": "1",
        })
        if code == 0 and marker in out:
            results.append((lang, "PASS", "marker '%s' found" % marker))
        else:
            results.append((lang, "FAIL", "run exit %d, marker '%s' %s:\n%s"
                            % (code, marker, "found" if marker in out else "MISSING",
                               "\n".join(out.splitlines()[:10]))))

    # coverage: every registry key must have a pong
    missing = [k for k in expected if k not in graphics or
               not os.path.isfile(os.path.join(PONG_ROOT, k, "pressSRC", "main.pressl"))]
    npass = sum(1 for _, s, _ in results if s == "PASS")
    nskip = sum(1 for _, s, _ in results if s == "SKIP")
    nfail = sum(1 for _, s, _ in results if s == "FAIL")
    print()
    for lang, status, detail in results:
        first = detail.splitlines()[0] if detail else ""
        print("%-4s %-14s %s" % (status, lang, first))
    print("\nsummary: pass=%d skip=%d fail=%d (registry keys=%d, pongs=%d)" %
          (npass, nskip, nfail, len(expected), len(graphics)))
    if missing:
        print("coverage FAIL: registry keys without a pong: %s" % ", ".join(sorted(missing)))
        return 1
    extra = [k for k in graphics if k not in expected]
    if extra:
        print("coverage note: extra pongs not in registry: %s" % ", ".join(sorted(extra)))
    if nfail:
        for lang, status, detail in results:
            if status == "FAIL":
                print("\n--- FAIL %s ---\n%s" % (lang, detail))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
