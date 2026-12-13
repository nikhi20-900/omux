#!/usr/bin/env bash
set -euo pipefail
fixture="$RUNNER_TEMP/omux-mac-package"
mkdir -p "$fixture/Sources/MacPairingFixture"
cp .github/verification/FixturePackage.swift "$fixture/Package.swift"
cp .github/verification/MacPairingFixture.swift "$fixture/Sources/MacPairingFixture/"
cp -R Sources/OmuxSessions "$fixture/Sources/"
swift build --package-path "$fixture" --build-system native --product MacPairingFixture

java_src="$RUNNER_TEMP/omux-java-pairing"
mkdir -p "$java_src/classes" "$java_src/deps"
for library in bcprov bctls bcutil; do
  curl -fsSL --retry 2 --max-time 45 "https://repo.maven.apache.org/maven2/org/bouncycastle/${library}-jdk18on/1.87/${library}-jdk18on-1.87.jar" -o "$java_src/deps/$library.jar"
done
curl -fsSL --retry 2 --max-time 45 https://repo.maven.apache.org/maven2/org/json/json/20250517/json-20250517.jar -o "$java_src/deps/json.jar"
# Only the AndroidKeyStore lookup is substituted on a desktop JVM.
cp Android/app/src/main/java/app/omux/android/{TerminalClient,Pairing,PairingFeedback}.java "$java_src/"
cp .github/verification/AndroidPairingProbe.java "$java_src/"
python3 - "$java_src/TerminalClient.java" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
start = s.index("    private static synchronized KeyStore.PrivateKeyEntry deviceIdentity()")
end = s.index("    private void establish(", start)
s = s[:start] + """    private static KeyStore.PrivateKeyEntry deviceIdentity() throws GeneralSecurityException, IOException {
        KeyStore store = KeyStore.getInstance("PKCS12");
        char[] password = "omux-fixture".toCharArray();
        try (var input = java.nio.file.Files.newInputStream(java.nio.file.Path.of(System.getProperty("omux.test.key")))) {
            store.load(input, password);
        }
        return (KeyStore.PrivateKeyEntry) store.getEntry("omux", new KeyStore.PasswordProtection(password));
    }

""" + s[end:]
p.write_text("\n".join(line for line in s.splitlines() if not line.startswith("import android.")) + "\n")
PY
keytool -genkeypair -alias omux -keyalg EC -groupname secp256r1 -dname "CN=Omux test fixture" \
  -storetype PKCS12 -storepass omux-fixture -keystore "$java_src/fixture.p12" -validity 1 -noprompt
javac --release 17 -cp "$java_src/deps/*" -d "$java_src/classes" "$java_src/"*.java
state=$(mktemp -d "$RUNNER_TEMP/omux-pairing.XXXXXX")
"$fixture/.build/debug/MacPairingFixture" "$state" > "$RUNNER_TEMP/omux-jvm-fixture.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$state"' EXIT
if ! java "-Domux.test.key=$java_src/fixture.p12" -cp "$java_src/classes:$java_src/deps/*" app.omux.android.AndroidPairingProbe "$state"; then
  tail -35 "$RUNNER_TEMP/omux-jvm-fixture.log"
  exit 1
fi
wait "$pid"
grep -F "Mac host confirmed one authenticated client" "$RUNNER_TEMP/omux-jvm-fixture.log"
