#!/usr/bin/env bash

set -euo pipefail

cd "$(dirname "$0")/../MiaoYanAndroid"

if [[ "${GITHUB_ACTIONS:-}" == true && -f "$RUNNER_TEMP/previous.apk" ]]; then
    ./gradlew :app:assembleLocalRelease
    version=$(sed -nE 's/^[[:space:]]*versionName = "([^"]+)".*/\1/p' app/build.gradle.kts)
    ANDROID_SERIAL=$(adb get-serialno) bash ../scripts/test-android-upgrade.sh "$RUNNER_TEMP/previous.apk" app/build/outputs/apk/localRelease/app-localRelease.apk "$version"
    adb uninstall com.tw93.miaoyan.android
fi
./gradlew :app:connectedDebugAndroidTest :app:assembleLocalRelease
adb install -r app/build/outputs/apk/localRelease/app-localRelease.apk
adb logcat -c
adb shell am start -W -n com.tw93.miaoyan.android/.MainActivity
sleep 5
adb shell pidof com.tw93.miaoyan.android

crash_log="$(adb logcat -d -s AndroidRuntime:E)"
if [[ "$crash_log" == *"FATAL EXCEPTION"* ]]; then
    printf '%s\n' "$crash_log" >&2
    exit 1
fi
