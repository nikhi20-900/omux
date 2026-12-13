#!/usr/bin/env bash
set -euo pipefail
app="$RUNNER_TEMP/omux-draft-build/Build/Products/Debug-iphonesimulator/OmuxMobile.app"
bundle=app.omux.mobile
entitlements="$RUNNER_TEMP/omux-draft-entitlements.plist"
python3 - "$entitlements" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({
        "application-identifier": "OMUXPROBE1.app.omux.mobile",
        "com.apple.developer.team-identifier": "OMUXPROBE1",
        "keychain-access-groups": ["OMUXPROBE1.app.omux.mobile"]
    }, f)
PY
codesign --force --sign - --timestamp=none --generate-entitlement-der --entitlements "$entitlements" "$app"
xcrun simctl bootstatus "$OMUX_DRAFT_DEVICE" -b

run_probe() (
  set -e
  xcrun simctl install "$OMUX_DRAFT_DEVICE" "$app" || return 1
  container=$(xcrun simctl get_app_container "$OMUX_DRAFT_DEVICE" "$bundle" data) || return 1
  documents="$container/Documents"
  mkdir -p "$documents"
  "$RUNNER_TEMP/omux-draft-mac/.build/debug/MacDraftFixture" "$documents" > "$RUNNER_TEMP/omux-draft-host.log" 2>&1 &
  pid=$!
  trap 'kill "$pid" 2>/dev/null || true; rm -f "$documents/draft-code" "$documents/draft-invitation"' EXIT
  for attempt in {1..40}; do
    if [[ -f "$documents/draft-invitation" ]]; then break; fi
    sleep 1
  done
  if [[ ! -f "$documents/draft-invitation" ]]; then
    tail -30 "$RUNNER_TEMP/omux-draft-host.log"
    return 1
  fi
  xcrun simctl launch "$OMUX_DRAFT_DEVICE" "$bundle" || return 1
  for attempt in {1..105}; do
    if [[ -f "$documents/draft-result" ]]; then
      if [[ -f "$documents/draft-progress" ]]; then cat "$documents/draft-progress"; fi
      cat "$documents/draft-result"
      echo
      test "$(cat "$documents/draft-result")" = PASS
      return
    fi
    sleep 2
  done
  tail -20 "$RUNNER_TEMP/omux-draft-host.log"
  if [[ -f "$documents/draft-progress" ]]; then cat "$documents/draft-progress"; fi
  echo "Timed out waiting for the iPhone draft test."
  return 1
)

if run_probe > "$RUNNER_TEMP/omux-draft-result.log" 2>&1; then
  cat "$RUNNER_TEMP/omux-draft-result.log"
  exit 0
fi
cat "$RUNNER_TEMP/omux-draft-result.log"
if ! grep -Fq "Unlock this phone to use its Omux pairing key." "$RUNNER_TEMP/omux-draft-result.log"; then
  exit 1
fi

echo "Simulator Keychain unavailable. Retrying with a test-only in-memory device key and the real Mac transport."
xcrun simctl uninstall "$OMUX_DRAFT_DEVICE" "$bundle"
python3 - <<'PY'
from pathlib import Path
path = Path("Sources/OmuxSessions/RemoteTerminalClient.swift")
source = path.read_text()
start = source.index("        #if os(iOS)", source.index("    private func signingKey()"))
end = source.index("        #endif", start) + len("        #endif")
path.write_text(source[:start] + "        let key = P256.Signing.PrivateKey()" + source[end:])
PY
xcodebuild -project Mobile/OmuxMobile.xcodeproj -scheme OmuxMobile \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$RUNNER_TEMP/omux-draft-build" \
  CODE_SIGNING_ALLOWED=NO build > "$RUNNER_TEMP/omux-draft-rebuild.log" 2>&1 || {
    rg -n -C 6 'error:|BUILD FAILED' "$RUNNER_TEMP/omux-draft-rebuild.log" || tail -100 "$RUNNER_TEMP/omux-draft-rebuild.log"
    exit 1
  }
run_probe
