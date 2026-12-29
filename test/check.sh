#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
zig fmt --check build.zig build.zig.zon src
zig build test --summary all
zig build
zig build run -- test/fixture
sh test/redirection.sh
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Reproduce exactly the manifest inputs and script from the same Git tree.
ref=06e285b480ca83dd0942ffb7751d559010656e69
repo="$work/smithers"
git init -q "$repo"
git -C "$repo" fetch -q --depth 1 --filter=blob:none https://github.com/smithersai/smithers.git "$ref"
git -C "$repo" sparse-checkout set --no-cone /pnpm-workspace.yaml /packages/repo-targets/scripts/workspace-packages.mjs package.json
git -C "$repo" checkout -q --detach FETCH_HEAD
test "$(git -C "$repo" rev-parse HEAD)" = "$ref"
fetch() {
    local name="$1" version="$2" digest="$3" target="$work/node_modules/$1"
    mkdir -p "$target"
    curl -fsSL "https://registry.npmjs.org/$name/-/$name-$version.tgz" -o "$work/pkg.tgz"
    if [[ "$(openssl dgst -sha512 -binary "$work/pkg.tgz" | openssl base64 -A)" != "$digest" ]]; then
        echo "Integrity check failed for $name $version" >&2
        exit 1
    fi
    tar -xzf "$work/pkg.tgz" -C "$target" --strip-components=1
}
fetch fdir 6.5.0 'tIbYtZbucOs0BRGqPJkshJUYdL+SDH7dVM8gjy+ERp3WAUjLEFJE+02kanyHtwjWOnwrKYBiwAmM0p4kLJAnXg=='
fetch picomatch 4.0.7 'qcJu88Q2IWqJsDD529JKMdwGm/dvInW4HvQnRwiH9JtihJvzGOscDtHE3x1pBKeUOTysQ8kVmLnJ2kJu7yhcGA=='
fetch tinyglobby 0.2.17 'wXR/dYpcqKmfWpEdZjiKJOwCNFndD0DMnrW/cYjVGttEkBfVgcLFHoNrlj47mjOVic9yyNu65alsgF4NQyTa2g=='
fetch yaml 2.9.1 '3NxN8+78OdzbT7C/WjGsyfPAtJaN3FNDsWxv7Y7mcDsT/oOmgW8BpyQQFFBnvZE3j9Y2Sdz1ULFLezL7Eb2yFw=='
node test/compare.mjs "$repo" "$PWD/zig-out/bin/workspace-packages" "$work/synthetic"
