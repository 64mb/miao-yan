#!/usr/bin/env bash
set -euo pipefail
export MIAOYAN_INTEROP_ROOT
MIAOYAN_INTEROP_ROOT=$(mktemp -d)
trap 'rm -rf "$MIAOYAN_INTEROP_ROOT"' EXIT
git init --bare --initial-branch=main "$MIAOYAN_INTEROP_ROOT/remote.git"
run_swift() {
    TEST_RUNNER_MIAOYAN_INTEROP_ROOT="$MIAOYAN_INTEROP_ROOT" TEST_RUNNER_MIAOYAN_INTEROP_PHASE="$1" \
        xcodebuild test -project MiaoYan.xcodeproj -scheme MiaoYan -destination platform=macOS CODE_SIGNING_ALLOWED=NO \
        -only-testing:MiaoYanTests/GitSyncFoundationTests/testGitTrashInterop
}
run_swift seed
git --git-dir="$MIAOYAN_INTEROP_ROOT/remote.git" rev-parse --verify refs/heads/main
(cd MiaoYanAndroid && ./gradlew :app:testDebugUnitTest --tests '*GitTrashInteropTest' --rerun --no-build-cache)
run_swift verify
test -f "$MIAOYAN_INTEROP_ROOT/verified.ok"
