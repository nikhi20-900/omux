import re
import shlex
import subprocess
import sys
import time
from pathlib import Path

root = Path(sys.argv[1])
artifact = root / "instrumentation.txt"
app = "app.omux.android"
code_file = "/data/local/tmp/omux-pairing-code"
ack_file = "/data/local/tmp/omux-pairing-ack"

def shell(command):
    return subprocess.run(["adb", "shell", command], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=35)

def wait(description, check, seconds=75):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = check()
        if result:
            return result
        time.sleep(0.4)
    raise RuntimeError(f"Timed out waiting for {description}.")

def execute(phase, alternate):
    if shell(f"pm clear {app}").returncode:
        raise RuntimeError("Could not reset the Android test app.")
    shell(f"rm -f {code_file} {ack_file}")
    (root / f"start-{phase}").touch()
    invite = root / f"link-{phase}"
    wait("the Mac invitation", invite.exists)
    link = invite.read_text().strip().replace("host=127.0.0.1", "host=10.0.2.2", 1)
    args = f"am instrument -w -e link {shlex.quote(link)} -e alternate {str(alternate).lower()} {app}.test/{app}.PairingUiProbe"
    with artifact.open("w") as output, subprocess.Popen(["adb", "shell", args], stdout=output, stderr=subprocess.STDOUT) as probe:
        def has_code():
            if probe.poll() is not None:
                report_failure()
            result = shell(f"cat {code_file} 2>/dev/null").stdout.strip()
            return result if re.fullmatch("[0-9]{6}", result) else None
        try:
            code = wait(f"Android confirmation in {phase}", has_code, 95)
            code_path = root / f"code-{phase}"
            pending_code = code_path.with_suffix(".tmp")
            pending_code.write_text(code)
            pending_code.replace(code_path)
            wait(f"Mac authentication in {phase}", (root / f"authenticated-{phase}").exists)
            shell(f"printf 1 > {ack_file}")
            probe.wait(timeout=85)
            if "PASS Android displayed the Mac fixture terminal." not in artifact.read_text():
                report_failure()
            (root / f"done-{phase}").touch()
            print(f"PASS {phase} pairing opened Terminals and displayed the running Mac fixture.", flush=True)
        finally:
            if probe.poll() is None:
                probe.terminate()

def report_failure():
    text = artifact.read_text()
    match = re.search(r"^FAIL (Timed out waiting for [^.]+\.|[A-Za-z]+)$", text, re.MULTILINE)
    raise RuntimeError(match[0] if match else "Android instrumentation exited before completing the scenario.")

try:
    execute("direct", False)
    execute("alternate", True)
except (RuntimeError, subprocess.TimeoutExpired) as error:
    if isinstance(error, RuntimeError):
        raise SystemExit(str(error)) from None
    raise SystemExit("Android instrumentation did not finish before its timeout.") from None
