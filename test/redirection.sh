#!/bin/sh
# Multiple programs may inherit one seekable stdout from a shell group.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin=./zig-out/bin/workspace-packages
{
    "$bin" test/fixture
    "$bin" --skip-symlinks test/fixture
} >"$tmp/out"
"$bin" test/fixture >>"$tmp/out"
cat >"$tmp/expected" <<'EXPECTED'
{"dir":"packages/core","name":"@sample/core"}
{"dir":"packages/core","name":"@sample/core"}
{"dir":"packages/core","name":"@sample/core"}
EXPECTED
diff -u "$tmp/expected" "$tmp/out"
