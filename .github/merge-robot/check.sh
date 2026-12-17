#!/usr/bin/env bash
# Merge robot checks for this repo (2026-12-17). The robot ships only when this exits 0.
# Default recipe: Node scripts that exist (typecheck, lint, test, build), then static checks
# (every HTML file parses and every local href/src it uses exists). Tune per repo.
set -euo pipefail
if [ -f package.json ]; then
  if   [ -f pnpm-lock.yaml ]; then corepack enable >/dev/null 2>&1 || npm i -g pnpm >/dev/null; pnpm install --frozen-lockfile; run="pnpm run"
  elif [ -f yarn.lock ]; then corepack enable >/dev/null 2>&1 || true; yarn install --frozen-lockfile; run="yarn run"
  elif [ -f package-lock.json ]; then npm ci --no-audit --no-fund; run="npm run"
  else npm install --no-audit --no-fund; run="npm run"; fi
  has() { node -e "process.exit((require('./package.json').scripts||{})['$1']?0:1)"; }
  ran=0
  for s in typecheck lint test build; do
    if has "$s"; then echo "== $s"; $run "$s"; ran=1; fi
  done
  [ "$ran" = 1 ] || echo "package.json has no typecheck/lint/test/build script; static checks only."
fi
python3 - <<'PY'
import html.parser, os, re, subprocess, sys, urllib.parse
files = [f for f in subprocess.run(["git", "ls-files", "*.html", "*.htm"], capture_output=True, text=True).stdout.split() if "node_modules/" not in f]
bad = []
class P(html.parser.HTMLParser):
    def __init__(s, f): super().__init__(); s.f = f
    def handle_starttag(s, tag, attrs):
        for k, v in attrs:
            if k not in ("href", "src") or not v: continue
            if re.match(r"^([a-z][a-z0-9+.-]*:|//|#|\{|\$|mailto:|tel:|data:|javascript:)", v, re.I): continue
            p = urllib.parse.unquote(v.split("#")[0].split("?")[0])
            if not p: continue
            t = os.path.normpath(p.lstrip("/") if p.startswith("/") else os.path.join(os.path.dirname(s.f), p))
            if not (os.path.exists(t) or os.path.exists(t + ".html") or os.path.exists(os.path.join(t, "index.html"))):
                bad.append(f"{s.f}: {tag} {k}={v} -> missing {t}")
for f in files:
    try: P(f).feed(open(f, encoding="utf-8", errors="strict").read())
    except Exception as e: bad.append(f"{f}: cannot read/parse ({e})")
print(f"static: {len(files)} HTML files checked")
if bad:
    print("\n".join(bad[:50])); sys.exit(1)
PY
for f in js/*.js; do node --check "$f"; done
python3 -c "
import glob,json
for f in glob.glob('data/*.json'): json.load(open(f))
print('data json ok')"
