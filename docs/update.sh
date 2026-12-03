#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

WEB=docs/_ign-web
HASH=$(git rev-parse --short HEAD)
STDOCPATH=$WEB/content/std.html

zig build
zig build -Dtarget=wasm32-wasi -Doptimize=small -Dfeatures=bundle_std

cp docs/*.md docs/*.html "$WEB/content/"
rm "$WEB/content/README.md"
cp zig-out/bin/revo.wasm "$WEB/static/engine/revo-wasi.wasm"

zig-out/bin/revo doc --html --splice src/base src/std < "$STDOCPATH" > std-output.html
mv std-output.html "$STDOCPATH"

cd "$WEB"
git add --all
if git diff --cached --quiet; then
  echo "nothing changed"
else
  git commit -m "auto update from #$HASH"
fi
