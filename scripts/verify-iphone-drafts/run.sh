set -euo pipefail

if ! command -v xcodegen >/dev/null; then
  brew install xcodegen
fi

fixture=$(mktemp -d)
cp scripts/verify-iphone-drafts/Host.swift scripts/pairing-compatibility/Swift/main.swift
export PAIRING_PACKAGE_PATH="$PWD"
swift build --package-path scripts/pairing-compatibility --product PairingCompatibility
bin=$(swift build --package-path scripts/pairing-compatibility --show-bin-path)
"$bin/PairingCompatibility" "$fixture" &
fixture_host=$!
trap 'kill "$fixture_host" 2>/dev/null || true' EXIT
for ((attempt=0; attempt<80; attempt++)); do
  if [[ -f "$fixture/fixture" ]]; then break; fi
  kill -0 "$fixture_host"
  sleep 0.25
done
test -f "$fixture/fixture"

mkdir -p Mobile/DraftVerification
cp scripts/verify-iphone-drafts/ComposerTests.swift Mobile/DraftVerification/
python3 - "$fixture/fixture" <<'PY'
import json
from pathlib import Path
import sys

port, invitation = Path(sys.argv[1]).read_text().splitlines()
assert port.isdecimal()
Path("Mobile/DraftVerification/Fixture.swift").write_text(
    f"let fixtureApprovalPort: UInt16 = {port}\n"
    f"let fixtureInvitation = {json.dumps(invitation)}\n"
)
project = Path("Mobile/project.yml")
spec = project.read_text().replace("        OmuxMobile: all\n", """        OmuxMobile: all
    test:
      targets:
        - DraftVerification
""", 1)
project.write_text(spec + """  DraftVerification:
    type: bundle.ui-testing
    platform: iOS
    deploymentTarget: "17.0"
    sources:
      - DraftVerification
    dependencies:
      - target: OmuxMobile
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: app.omux.mobile.draftverification
        GENERATE_INFOPLIST_FILE: YES
        TEST_TARGET_NAME: OmuxMobile
        SWIFT_VERSION: "5.0"
""")
PY

(cd Mobile && xcodegen generate)
xcodebuild -project Mobile/OmuxMobile.xcodeproj -scheme OmuxMobile \
  -destination "platform=iOS Simulator,id=$OMUX_SIMULATOR" -parallel-testing-enabled NO \
  -resultBundlePath "$fixture/Composer.xcresult" CODE_SIGNING_ALLOWED=NO test
