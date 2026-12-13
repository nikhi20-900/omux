#!/usr/bin/env bash
set -euo pipefail
app="$RUNNER_TEMP/omux-draft-build/Build/Products/Debug-iphonesimulator/OmuxMobile.app"
bundle=app.omux.mobile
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
run_probe
