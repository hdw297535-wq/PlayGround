#!/usr/bin/env bash
set -euo pipefail

run() {
  /usr/bin/time -p "$@"
}

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PORT="${PORT:-3000}"
export PORT
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo "PORT must be between 1 and 65535." >&2; exit 1; }

cd "$PROJECT_DIR"
OUTPUT_DIR="${BUILD_DIR:-dist}"
if [[ "$OUTPUT_DIR" != /* ]]; then
  OUTPUT_DIR="$PROJECT_DIR/$OUTPUT_DIR"
fi
run mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(run realpath "$OUTPUT_DIR")"
case "$OUTPUT_DIR/" in
  "$PROJECT_DIR/"*) ;;
  *) echo "Built static output must stay inside PROJECT_DIR: $OUTPUT_DIR" >&2; exit 1 ;;
esac

if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
    run npm ci --no-audit --no-fund
  else
    run npm install --no-audit --no-fund
  fi
  if run node -e 'const p=require(process.argv[1]); process.exit(p.scripts?.build ? 0 : 1)' "$PROJECT_DIR/package.json"; then
    run npm run build
  elif [[ ! -f "$OUTPUT_DIR/index.html" ]]; then
    echo "package.json has no build script and $OUTPUT_DIR/index.html is missing." >&2
    exit 1
  fi
elif [[ -f "$PROJECT_DIR/index.html" ]]; then
  run python3 - "$PROJECT_DIR" "$OUTPUT_DIR" <<'PY'
import os
import shutil
import sys
source, destination = sys.argv[1:]
skip = {'.git', '.agents', '.github', '.omgithub', 'node_modules', 'dist', '__pycache__'}
for name in os.listdir(source):
    if name in skip or name.startswith('.'):
        continue
    src, dst = os.path.join(source, name), os.path.join(destination, name)
    if os.path.isdir(src):
        shutil.copytree(src, dst, dirs_exist_ok=True)
    elif os.path.isfile(src):
        shutil.copy2(src, dst)
PY
elif [[ -f "$OUTPUT_DIR/index.html" ]]; then
  : # Existing generated static output is ready to serve.
else
  echo "No app source or static entry point found; preparing an explicit setup-status page." >&2
  run node - "$OUTPUT_DIR/index.html" <<'NODE'
const fs = require('node:fs')
const path = process.argv[2]
const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><link rel="icon" href="data:,"><title>Preview setup status</title>
<style>
:root{color-scheme:dark;font:16px/1.6 system-ui,sans-serif;background:#101411;color:#f0eadc}*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;padding:24px;background:radial-gradient(ellipse at 50% 20%,#3b3426 0,#171a16 48%,#101411 100%)}main{width:min(720px,100%);padding:clamp(28px,6vw,56px);border:1px solid #736347;border-radius:20px;background:#1a1e19eF;box-shadow:0 24px 80px #0008}p{color:#d5c7a8}h1{font-size:clamp(2rem,6vw,3.8rem);line-height:1.04;margin:.4em 0;color:#f2d89e}.badge{display:inline-block;border:1px solid #a48b5e;border-radius:999px;padding:5px 12px;color:#e5c27c;font-size:.78rem;letter-spacing:.1em;text-transform:uppercase}.detail{margin-top:28px;padding-top:20px;border-top:1px solid #ffffff20;color:#b8c0b3;font-size:.9rem}
</style></head><body><main data-preview-status="missing-project-source"><span class="badge">Preview server is ready</span><h1>No application source found</h1><p>This repository currently has no <code>index.html</code> or buildable <code>package.json</code>. The page confirms that the static preview and capture pipeline are running; add the app source to replace this setup notice.</p><div class="detail">Built output: dist · HTTP port: ${process.env.PORT || '3000'}</div></main></body></html>`
fs.writeFileSync(path, html)
NODE
fi

[[ -f "$OUTPUT_DIR/index.html" ]] || { echo "Static build must contain index.html: $OUTPUT_DIR" >&2; exit 1; }

run node - "$PROJECT_DIR" "$OUTPUT_DIR" <<'NODE'
const fs = require('node:fs')
const path = require('node:path')
const [project, directory] = process.argv.slice(2)
const target = '/home/runner/work/_temp/omgithub-web/deployment-output.json'
fs.mkdirSync(path.dirname(target), { recursive: true })
fs.writeFileSync(target, JSON.stringify({ project: path.resolve(project), directory: path.resolve(directory) }))
NODE

echo "Serving static project from $OUTPUT_DIR on 0.0.0.0:$PORT"
run python3 -m http.server "$PORT" --bind 0.0.0.0 --directory "$OUTPUT_DIR"
