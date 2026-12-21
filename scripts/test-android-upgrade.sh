#!/usr/bin/env bash
set -euo pipefail
previous=${1:?previous APK}
candidate=${2:?candidate APK}
package=com.tw93.miaoyan.android
[[ "${ANDROID_SERIAL:-}" == emulator-* ]]
[[ "$(adb shell getprop ro.kernel.qemu)" == 1 ]]
if adb shell pm path "$package" | grep -q '^package:'; then
    echo "Use a fresh emulator" >&2
    exit 1
fi
adb install "$previous"
launch() {
    adb shell am start -W -n "$package/.MainActivity"
    sleep 5
    adb shell pidof "$package"
}
launch
adb shell am force-stop "$package"
identity() {
    adb shell dumpsys package "$package" | grep -E 'firstInstallTime=|appId='
}
before=$(identity)
adb install -r "$candidate"
launch
[[ "$before" == "$(identity)" ]]
actual=$(adb shell dumpsys package "$package" | awk -F= '/^[[:space:]]*versionName=/{print $2}')
[[ "$actual" == "${3:?expected version}" ]]
