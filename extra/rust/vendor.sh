#!/bin/sh
# to be ran right before `cargo publish`
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
dst="$here/revo-sys/vendor"

rm -rf "$dst"
mkdir -p "$dst"

cp -R "$root/src" "$root/build.zig" "$root/build.zig.zon" "$root/LICENSE.txt" "$dst/"
