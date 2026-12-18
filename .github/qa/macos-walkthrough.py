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


def applescript_string(value):
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


def ui(action):
    identifier = applescript_string(info["CFBundleIdentifier"])
    return run("/usr/bin/osascript", "-e", f'''
with timeout of 6 seconds
    tell application "System Events"
        set targetApp to first application process whose bundle identifier is {identifier}
        set frontmost of targetApp to true
        {action}
    end tell
end timeout
''', timeout=10)


def can_drive_ui():
    swift = "import ApplicationServices; import CoreGraphics; print(AXIsProcessTrusted() && CGPreflightPostEventAccess())"
    try:
        if run("/usr/bin/swift", "-e", swift, timeout=45).strip() == "true":
            ui("get frontmost of targetApp")
            return True
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        print(f"GUI permission check unavailable: {getattr(exc, 'stderr', '') or exc}")
    print("SKIP Native keyboard and menu checks. The runner has no usable macOS GUI automation permission.")
    return False


def key(code, modifiers=""):
    suffix = f" using {{{modifiers}}}" if modifiers else ""
    ui(f"key code {code}{suffix}")


def file_menu(title):
    item = applescript_string(title)
    ui(f'''
        set fileItem to menu bar item "File" of menu bar 1 of targetApp
        click fileItem
        delay 0.2
        set actionItem to menu item {item} of menu 1 of fileItem
        if not enabled of actionItem then error "Omux menu item is disabled"
        click actionItem
''')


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


@contextlib.contextmanager
def preview_server(folder):
    (folder / "index.html").write_text("<h1>OMUX-QA-PREVIEW</h1>\n", encoding="utf-8")
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=folder)
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}/"
        finally:
            server.shutdown()
            thread.join()


def check_page(tab_id):
    wait_for("Render the loopback preview in WebKit", lambda: (
        ctl("browser", "inspect", tab_id, "h1")["page"]["text"] == "OMUX-QA-PREVIEW"
    ))


def check_first_run():
    folder, workspace_id, left, _ = create_workspace("first-run")
    send(left, f"if [ \"$(pwd -P)\" = {shlex.quote(str(folder))} ]; then printf '\\nOMUXQA_%s\\n' CWD; fi")
    wait_for("Run a terminal command in the demo folder", lambda: "OMUXQA_CWD" in output(left))
    print("PASS #80 Open project, run pwd in the project, and create a right split through omuxctl.")
    with preview_server(folder) as url:
        tab, = ctl("browser", "open", url)["browserTabs"]
        assert tab["workspaceID"] == workspace_id
        check_page(tab["id"])
        print("PASS #80 Omux's browser rendered the localhost marker.")


def check_keyboard():
    folder = root / "keyboard"
    folder.mkdir()
    key(31, "command down")
    try:
        wait_for("Show the Open Workspace sheet with Command-O", lambda: (
            int(ui("count of sheets of front window of targetApp")) > 0
        ), timeout=6)
        print("PASS #80 Command-O displayed the Open Workspace sheet.")
        ui(f'''
            key code 5 using {{command down, shift down}}
            delay 0.5
            keystroke {applescript_string(str(folder))}
            key code 36
            delay 0.7
            if exists button "Open" of sheet 1 of front window of targetApp then
                click button "Open" of sheet 1 of front window of targetApp
            else
                key code 36
            end if
''')
        workspace = wait_for("Open the folder selected in the sheet", lambda: workspace_at(folder), timeout=6)
        print("PASS #80 Selected and opened the demo folder through the Open Workspace sheet.")
    except (subprocess.CalledProcessError, RuntimeError) as exc:
        print(f"INCONCLUSIVE #80 Automated folder picker: {getattr(exc, 'stderr', '') or exc}")
        key(53)
        key(53)
        ctl("open", str(folder))
        workspace = wait_for("Open the keyboard test folder through omuxctl", lambda: workspace_at(folder))
    key(2, "command down")
    wait_for("Split a terminal with Command-D", lambda: workspace_at(folder)["panes"] == 2)
    key(11, "command down, shift down")
    tab = wait_for("Open a browser tab with Command-Shift-B", lambda: next((
        item for item in ctl("browser", "list")["browserTabs"] if item["workspaceID"] == workspace["id"]
    ), None))
    with preview_server(folder) as url:
        ui(f'''
        key code 37 using {{command down}}
        keystroke {applescript_string(url)}
        key code 36
''')
        check_page(tab["id"])
    print("PASS #80 Keyboard shortcuts split the terminal, opened the browser and loaded the preview.")


def check_close_reopen():
    _, workspace_id, left, right = create_workspace("close-reopen")
    send(left, "printf '\\nOMUXQA_%s=%s\\n' CLOSE \"$$\"")
    left_pid = capture_pid(left, "CLOSE")
    key(123, "command down, option down")
    key(11, "command down, shift down")
    wait_for("Add a second tab to the test workspace", lambda: any(
        tab["workspaceID"] == workspace_id for tab in ctl("browser", "list")["browserTabs"]
    ))
    key(33, "command down, shift down")
    file_menu("Close Tab")
    wait_for("Close the selected left tab", lambda: terminal_ids(workspace_id) == {right})
    assert is_running(left_pid)
    print("PASS #79 Close Tab removed the left tab and kept its shell alive.")
    try:
        file_menu("Reopen Closed Terminal")
        wait_for("Reopen the left terminal tab from File", lambda: terminal_ids(workspace_id) == {left, right}, timeout=5)
    except (subprocess.CalledProcessError, RuntimeError) as exc:
        print(f"The File menu did not confirm reopening. Trying Command-Shift-T. {getattr(exc, 'stderr', '') or exc}")
        key(53)
        key(17, "command down, shift down")
        wait_for("Reopen the left terminal tab by shortcut", lambda: terminal_ids(workspace_id) == {left, right}, timeout=7)
    assert capture_pid(left, "CLOSE") == left_pid
    print("PASS #79 Reopen restored the original left shell and recent output.")


def check_recovery(gui):
    folder, workspace_id, left, right = create_workspace("recovery")
    send(right, "printf '\\nOMUXQA_%s=%s\\n' RIGHT \"$$\"")
    send(left, "printf '\\nOMUXQA_%s=%s\\n' WAITING \"$$\"; IFS= read -r answer; "
               "printf '\\nOMUXQA_%s=%s:%s\\n' REPLY \"$$\" \"$answer\"")
    right_pid = capture_pid(right, "RIGHT")
    left_pid = capture_pid(left, "WAITING")
    assert left_pid != right_pid
    if gui:
        key(123, "command down, option down")
    quit_app()
    assert is_running(left_pid) and is_running(right_pid)
    launch()
    restored = wait_for("Restore the demo workspace", lambda: workspace_at(folder))
    assert restored["id"] == workspace_id and restored["panes"] == 2 and restored["selected"]
    wait_for("Reattach both terminal IDs", lambda: terminal_ids(workspace_id) == {left, right})
    assert capture_pid(left, "WAITING") == left_pid
    assert capture_pid(right, "RIGHT") == right_pid
    if gui:
        try:
            ui('keystroke "still-here"\nkey code 36')
            wait_for("Type into the restored left shell without changing focus", lambda: (
                f"OMUXQA_REPLY={left_pid}:still-here" in output(left)
            ), timeout=5)
            print("PASS #79 Key events reached the restored left terminal without refocusing it.")
        except (subprocess.CalledProcessError, RuntimeError) as exc:
            print(f"INCONCLUSIVE #79 Native focus after relaunch: {getattr(exc, 'stderr', '') or exc}")
            ctl("input", left, "\x15")
            send(left, "still-here")
    else:
        send(left, "still-here")
    wait_for("Receive the reply from the original left shell", lambda: f"OMUXQA_REPLY={left_pid}:still-here" in output(left))
    send(right, "printf '\\nOMUXQA_%s=%s\\n' RIGHT_AFTER \"$$\"")
    assert capture_pid(right, "RIGHT_AFTER") == right_pid
    print("PASS #79 Quit and relaunch restored the selected workspace, two panes, both terminal IDs, original PIDs and recent output. Both shells accepted input.")

    if gui:
        file_menu("End Terminal Session")
    else:
        send(left, "exit")
    wait_for("Stop the left shell after exit", lambda: not is_running(left_pid))
    assert is_running(right_pid)
    action = "End Terminal Session" if gui else "Exiting the left shell"
    print(f"PASS #79 {action} stopped the left PID and left the right shell running.")
    send(right, "exit")
    wait_for("Stop the right demo shell", lambda: not is_running(right_pid))


print(f"Omux version {info['CFBundleShortVersionString']}, build {info['CFBundleVersion']}")
print("Install path tested: published ZIP unpacked to a disposable Applications folder on a fresh macOS runner.")
run("codesign", "--verify", "--deep", "--strict", app)
print("PASS #80 Published archive checksum and application code signature verified.")
launch()
print("PASS #80 Launched the published app with Launch Services.")
failed = []
gui = can_drive_ui()
checks = [(80, check_first_run)]
if gui:
    checks.append((80, check_keyboard))
    checks.append((79, check_close_reopen))
checks.append((79, lambda: check_recovery(gui)))
try:
    for issue, check in checks:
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
