#!/bin/sh
set -eu

PATH=$PATH:$HOME/.local/bin:/opt/homebrew/bin:$HOME/.bun/bin
export PATH

if [ "$#" -gt 1 ]; then
    printf 'Usage: %s [output-path]\n' "$0" >&2
    exit 2
fi

if [ -z "$(command -v bun)" ]; then
    printf 'ERROR: bun was not found on PATH; install Bun before running deploy/pack-ehpk.sh\n' >&2
    exit 1
fi

caller_dir=$(pwd -P)
output=${1:-./claude-code-g2.ehpk}
case "$output" in
    /*) ;;
    *) output=$caller_dir/$output ;;
esac
script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
root=${CCG2_ROOT:-$(dirname "$script_dir")}
root=$(CDPATH='' cd -P "$root" && pwd)

action() { printf '%s\n' "$*"; }

action 'Create temporary package build directory'
work=$(mktemp -d "${TMPDIR:-/tmp}/ccg2-pack.XXXXXX")
cleanup() {
    action "Remove temporary package build directory \"$work\""
    rm -rf "$work"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

action "cd \"$root/frontend\" && bun install"
(cd "$root/frontend" && bun install)
action "cd \"$root/frontend\" && bun x vite build --base ./ --outDir \"$work/dist\" --emptyOutDir"
(cd "$root/frontend" && bun x vite build --base ./ --outDir "$work/dist" --emptyOutDir)

sdk_package=$root/frontend/node_modules/@evenrealities/even_hub_sdk/package.json
action "Read SDK version from \"$sdk_package\" with sed"
sdk_ver=
if [ -f "$sdk_package" ]; then
    sdk_ver=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$sdk_package")
fi
if [ -z "$sdk_ver" ]; then
    printf 'ERROR: SDK version not found in %s\n' "$sdk_package" >&2
    exit 1
fi

package=$work/claude-code-g2.ehpk
action "cd \"$root/frontend\" && bun x @evenrealities/evenhub-cli pack app.json \"$work/dist\" --sdk-ver \"$sdk_ver\" -o \"$package\""
if ! (cd "$root/frontend" && bun x @evenrealities/evenhub-cli pack app.json "$work/dist" --sdk-ver "$sdk_ver" -o "$package"); then
    printf 'ERROR: pack failed to produce %s\n' "$package" >&2
    exit 1
fi
action "Verify \"$package\" is nonempty and starts with EHPK"
if [ ! -s "$package" ] || [ "$(head -c 4 "$package")" != EHPK ]; then
    printf 'ERROR: expected a nonempty EHPK package at %s\n' "$package" >&2
    exit 1
fi

output_dir=$(dirname "$output")
action "mkdir -p \"$output_dir\""
mkdir -p "$output_dir"
output=$(CDPATH='' cd -P "$output_dir" && pwd)/$(basename "$output")
action "cp \"$package\" \"$output\""
cp "$package" "$output"
action "wc -c < \"$output\""
size=$(wc -c < "$output" | tr -d '[:space:]')
printf 'Package: %s\nBytes: %s\n' "$output" "$size"
action "shasum -a 256 \"$output\""
shasum -a 256 "$output"
