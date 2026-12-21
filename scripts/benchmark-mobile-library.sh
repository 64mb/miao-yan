#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/miaoyan-scale.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -module-cache-path "$work/modules" \
    MiaoYanMobile/Services/{FileReader,PinService,NoteSearchReader}.swift \
    scripts/MobileLibraryBenchmark.swift -o "$work/benchmark"
for count in 1000 10000 50000; do
    "$work/benchmark" prepare "$work/$count" "$count"
    "$work/benchmark" measure "$work/$count" "$count"
done
