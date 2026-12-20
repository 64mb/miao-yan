#!/usr/bin/env bash
set -euo pipefail

cli="$(dirname "$0")/miaoyan"
export MIAOYAN_PATH
MIAOYAN_PATH=$(mktemp -d)
trap 'rm -rf "$MIAOYAN_PATH"' EXIT
mkdir -p "$MIAOYAN_PATH/archive/.Trash/items/id" "$MIAOYAN_PATH/live"
echo deleted > "$MIAOYAN_PATH/archive/.Trash/items/id/removed.md"
echo active > "$MIAOYAN_PATH/live/visible.md"

if bash "$cli" cat removed >/dev/null 2>&1; then
    echo "title lookup returned a deleted note" >&2
    exit 1
fi
[[ "$(bash "$cli" cat visible)" == active ]]
[[ "$(bash "$cli" list)" == live* ]]
if bash "$cli" search deleted >/dev/null 2>&1; then
    exit 1
fi
