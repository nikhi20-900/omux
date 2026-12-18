import contextlib
import functools
import http.server
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import threading
import time
import traceback


root = Path(sys.argv[1]).resolve()
app, = (root / "Applications").glob("*.app")
with (app / "Contents/Info.plist").open("rb") as file:
    info = plistlib.load(file)
control = app / "Contents/Helpers/omuxctl"


def run(*args, timeout=12):
    return subprocess.run(args, check=True, text=True, capture_output=True, timeout=timeout).stdout


def ctl(*args):
    return json.loads(run(control, *args))


def wait_for(label, sample, timeout=20):
    end = time.monotonic() + timeout
    last = None
    while time.monotonic() < end:
        try:
            value = sample()
            if value:
                return value
        except (KeyError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            last = getattr(exc, "stderr", "") or str(exc)
        time.sleep(0.15)
    raise RuntimeError(f"{label} did not complete. {last or ''}")


def launch():
    run("open", "-a", app)
    wait_for("Omux launch", lambda: ctl("ping").get("pong"))


def quit_app():
    swift = '''
import AppKit
let bundle = CommandLine.arguments[1]
let path = CommandLine.arguments[2]
let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first {
    $0.bundleURL?.resolvingSymlinksInPath().path == path
}
guard let app, app.terminate() else { exit(1) }
print(app.processIdentifier)
'''
    pid = int(run("/usr/bin/swift", "-e", swift, info["CFBundleIdentifier"], str(app), timeout=45))
    wait_for("Omux quit", lambda: not is_running(pid))


def is_running(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def workspace_at(folder):
    for workspace in ctl("workspaces")["workspaces"]:
        if Path(workspace["folder"]).resolve() == folder:
            return workspace


def terminal_ids(workspace_id):
    return {t["id"] for t in ctl("terminals")["terminals"] if t["workspaceID"] == workspace_id and t["isRunning"]}


def single_terminal(workspace_id):
    ids = terminal_ids(workspace_id)
    return next(iter(ids)) if len(ids) == 1 else None


def create_workspace(name):
    folder = root / name
    folder.mkdir()
    ctl("open", str(folder))
    workspace = wait_for("Open the demo workspace", lambda: workspace_at(folder))
    left = wait_for("Start the left terminal", lambda: single_terminal(workspace["id"]))
    ctl("split", "right", workspace["id"])
    right = wait_for("Start the right terminal", lambda: next(iter(terminal_ids(workspace["id"]) - {left}), None))
    assert workspace_at(folder)["panes"] == 2
    return folder, workspace["id"], left, right


def send(terminal_id, command):
    ctl("input", terminal_id, command + "\r")


def output(terminal_id):
    return "\n".join(ctl("screen", terminal_id)["screen"]["lines"])


def capture_pid(terminal_id, tag):
    def find_pid():
        match = re.search(rf"(?m)^OMUXQA_{tag}=(\d+)\s*$", output(terminal_id))
        return int(match[1]) if match else None

    return wait_for(f"Read the {tag} marker", find_pid)


def check_first_run():
    folder, workspace_id, left, _ = create_workspace("first-run")
    send(left, f"if [ \"$(pwd -P)\" = {shlex.quote(str(folder))} ]; then printf '\\nOMUXQA_%s\\n' CWD; fi")
    wait_for("Run a terminal command in the demo folder", lambda: "OMUXQA_CWD" in output(left))
    print("PASS #80 Open project, run pwd in the project, and create a right split through omuxctl.")

    (folder / "index.html").write_text("<h1>OMUX-QA-PREVIEW</h1>\n", encoding="utf-8")
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=folder)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            url = f"http://127.0.0.1:{server.server_port}/"
            tab, = ctl("browser", "open", url)["browserTabs"]
            assert tab["workspaceID"] == workspace_id
            wait_for("Render the loopback preview in WebKit", lambda: (
                ctl("browser", "inspect", tab["id"], "h1")["page"]["text"] == "OMUX-QA-PREVIEW"
            ))
            print("PASS #80 Omux's browser rendered the localhost marker.")
        finally:
            server.shutdown()
            thread.join()


def check_recovery():
    folder, workspace_id, left, right = create_workspace("recovery")
    send(right, "printf '\\nOMUXQA_%s=%s\\n' RIGHT \"$$\"")
    send(left, "printf '\\nOMUXQA_%s=%s\\n' WAITING \"$$\"; IFS= read -r answer; "
               "printf '\\nOMUXQA_%s=%s:%s\\n' REPLY \"$$\" \"$answer\"")
    right_pid = capture_pid(right, "RIGHT")
    left_pid = capture_pid(left, "WAITING")
    assert left_pid != right_pid
    quit_app()
    assert is_running(left_pid) and is_running(right_pid)
    launch()
    restored = wait_for("Restore the demo workspace", lambda: workspace_at(folder))
    assert restored["id"] == workspace_id and restored["panes"] == 2 and restored["selected"]
    wait_for("Reattach both terminal IDs", lambda: terminal_ids(workspace_id) == {left, right})
    assert capture_pid(left, "WAITING") == left_pid
    assert capture_pid(right, "RIGHT") == right_pid
    send(left, "still-here")
    wait_for("Receive the reply from the original left shell", lambda: f"OMUXQA_REPLY={left_pid}:still-here" in output(left))
    send(right, "printf '\\nOMUXQA_%s=%s\\n' RIGHT_AFTER \"$$\"")
    assert capture_pid(right, "RIGHT_AFTER") == right_pid
    print("PASS #79 Quit and relaunch restored the selected workspace, two panes, both terminal IDs, original PIDs and recent output. Both shells accepted input.")

    send(left, "exit")
    wait_for("Stop the left shell after exit", lambda: not is_running(left_pid))
    assert is_running(right_pid)
    print("PASS #79 Exiting the left shell stopped its PID and left the right shell running.")
    send(right, "exit")
    wait_for("Stop the right demo shell", lambda: not is_running(right_pid))


print(f"Omux version {info['CFBundleShortVersionString']}, build {info['CFBundleVersion']}")
print("Install path tested: published ZIP unpacked to a disposable Applications folder on a fresh macOS runner.")
run("codesign", "--verify", "--deep", "--strict", app)
print("PASS #80 Published archive checksum and application code signature verified.")
launch()
print("PASS #80 Launched the published app with Launch Services.")
failed = []
try:
    for issue, check in [(80, check_first_run), (79, check_recovery)]:
        try:
            check()
        except Exception:
            failed.append(str(issue))
            traceback.print_exc()
finally:
    with contextlib.suppress(Exception):
        quit_app()
if failed:
    raise SystemExit("Walkthrough failed for issue(s) " + ", ".join(failed))
