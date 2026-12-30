#!/bin/bash
# Start the Release app on a fresh iPhone Duo and iPhone. Journeys test a Debug build, and build 94 passed them
# but closed on opening on a real Duo: its first page needed more than a phone's 1 MB main stack.
# The project gives the simulator app that same stack. A copy with 512 KB checks that half of it stays free.
set -euo pipefail
out="$RUNNER_TEMP/start-check"
id=com.wolfsblvt.petitplanet.journal
mkdir -p "$out"
xcodebuild build -quiet -project PlanetJournal.xcodeproj -scheme PlanetJournal -disablePackageRepositoryCache \
  -configuration Release -destination 'generic/platform=iOS Simulator' ARCHS=arm64 -derivedDataPath "$RUNNER_TEMP/start-build"
app="$RUNNER_TEMP/start-build/Build/Products/Release-iphonesimulator/PlanetJournal.app"

with_stack() {
  mkdir -p "$RUNNER_TEMP/stack-$1"
  ditto "$app" "$RUNNER_TEMP/stack-$1/PlanetJournal.app"
  python3 - "$RUNNER_TEMP/stack-$1/PlanetJournal.app/PlanetJournal" "$1" <<'P'
import struct, sys
path, kilobytes = sys.argv[1], int(sys.argv[2])
data = bytearray(open(path, "rb").read())
offset, LC_MAIN = 32, 0x80000028
for _ in range(struct.unpack_from("<I", data, 16)[0]):
    command, size = struct.unpack_from("<II", data, offset)
    if command == LC_MAIN:
        before = struct.unpack_from("<Q", data, offset + 16)[0]
        assert before == 1 << 20, f"The project should set a 1 MB main stack, not {before}"
        struct.pack_into("<Q", data, offset + 16, kilobytes << 10)
    offset += size
open(path, "wb").write(data)
P
  codesign -f -s - "$RUNNER_TEMP/stack-$1/PlanetJournal.app"
}

failed=0
sizes="${START_STACKS:-1024 512}"
for size in $sizes; do with_stack "$size"; done
for wanted in '^iPhone Duo$' '^iPhone [0-9]+ Pro$'; do
  read -r runtime type name < <(xcrun simctl list runtimes --json | jq -r --arg wanted "$wanted" '
    [.runtimes[] | select(.isAvailable) | . as $runtime | .supportedDeviceTypes[]? | select(.name | test($wanted))
     | {runtime: $runtime.identifier, version: ($runtime.version | split(".") | map(tonumber)), type: .identifier, name}]
    | max_by(.version, .name) | "\(.runtime) \(.type) \(.name | gsub(" "; "-"))"')
  device=$(xcrun simctl create "Start $name" "$type" "$runtime")
  xcrun simctl bootstatus "$device" -b >/dev/null
  for language in en de; do
    for size in $sizes; do
      xcrun simctl uninstall "$device" "$id" 2>/dev/null || true
      xcrun simctl install "$device" "$RUNNER_TEMP/stack-$size/PlanetJournal.app"
      pid=$(xcrun simctl launch "$device" "$id" -AppleLanguages "($language)" | awk '{print $NF}')
      sleep 12
      if kill -0 "$pid"; then echo "$name $language with $size KB: running"
      else echo "::error::$name $language with $size KB: closed on opening"; failed=1; fi
      xcrun simctl io "$device" screenshot "$out/$name-$language-$size.png" >/dev/null 2>&1 \
        || echo "No picture of $name. Simctl can't take one of the Duo."
      xcrun simctl terminate "$device" "$id" 2>/dev/null || true
    done
  done
  xcrun simctl shutdown "$device"
done
sleep 5
cp ~/Library/Logs/DiagnosticReports/PlanetJournal*.ips "$out/" 2>/dev/null || true
exit "$failed"
