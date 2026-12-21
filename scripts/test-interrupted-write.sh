#!/usr/bin/env bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/write.swift" <<'SWIFT'
import Foundation
enum AppDelegate {
    static func trackError(_ error: Error, context: String) { fatalError(context) }
}
struct Writer {
SWIFT
sed -n '/^    private func writeReplacingExistingFile(/,/^    }$/p; /^    static func swapExistingFile(/,/^    }$/p' Business/Note.swift | sed 's/private func writeReplacingExistingFile/func writeReplacingExistingFile/' >> "$work/write.swift"
cat >> "$work/write.swift" <<'SWIFT'
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let target = root.appendingPathComponent("note.md")
let text = String(repeating: "新", count: 2_000_000)
try Data().write(to: root.appendingPathComponent("ready"))
while true {
    try Writer().writeReplacingExistingFile(FileWrapper(regularFileWithContents: Data(text.utf8)), at: target, originalContentsURL: target)
}
SWIFT
xcrun swiftc "$work/write.swift" -o "$work/write"
python3 - "$work" <<'PY'
import pathlib, subprocess, sys, time
root = pathlib.Path(sys.argv[1])
target = root / 'note.md'
ready = root / 'ready'
expected = '新'.encode() * 2_000_000
for delay in (0, .002, .005, .01, .025, .05, None):
    target.write_bytes(b'old')
    ready.unlink(missing_ok=True)
    with subprocess.Popen([root / 'write', root]) as child:
        try:
            deadline = time.monotonic() + 10
            while not ready.exists():
                if child.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError('writer failed to start')
                time.sleep(.001)
            if delay is None:
                while target.stat().st_size != len(expected):
                    if time.monotonic() > deadline:
                        raise RuntimeError('no completed write')
                    time.sleep(.001)
            else:
                time.sleep(delay)
        finally:
            child.kill()
            child.wait()
    assert child.returncode == -9
    assert target.read_bytes() in (b'old', expected)
PY
