import re
import shlex
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(sys.argv[1])
approval = re.compile(r"Enter this code in Mobile Access on your Mac: ([0-9]{6})")
app = "app.omux.android"
fixture_title = "Omux Pairing Fixture"
unreachable = "Couldn’t reach the Mac. Check Wi-Fi or Tailscale and make sure Mobile Access is on."

def adb(*args):
    # Commands can contain a one-use pairing link. Keep output and errors private.
    result = subprocess.run(["adb", *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=25)
    if result.returncode != 0:
        raise RuntimeError("ADB command failed.")
    return result.stdout

def shell(command):
    return adb("shell", command)

def screen():
    try:
        shell("rm -f /sdcard/omux-ui.xml; uiautomator dump /sdcard/omux-ui.xml")
        return tuple(ET.fromstring(adb("exec-out", "cat", "/sdcard/omux-ui.xml")).iter("node"))
    except (RuntimeError, ET.ParseError, subprocess.TimeoutExpired):
        return ()

def wait(description, check, seconds=55):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = check()
        if result is not None and result is not False:
            return result
        time.sleep(0.3)
    raise RuntimeError(f"Timed out waiting for {description}.")

def with_text(nodes, label):
    return next((node for node in nodes if node.get("text") == label), None)

def visible(nodes, *labels):
    return all(with_text(nodes, label) is not None for label in labels)

def tap(node):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", node.get("bounds")))
    shell(f"input tap {(x1 + x2) // 2} {(y1 + y2) // 2}")

def enter_link(link):
    field = wait("an editable pairing link", lambda: next(
        (n for n in screen() if n.get("class") == "android.widget.EditText" and n.get("enabled") == "true"), None))
    tap(field)
    shell("input keyevent 123 " + "67 " * len(field.get("text", "")))
    shell("input text " + shlex.quote(link))
    keyboard = shell("dumpsys input_method | grep 'mInputShown=' || true")
    if "mInputShown=true" in keyboard:
        shell("input keyevent 4")
    tap(wait("Connect button", lambda: with_text(screen(), "Connect")))

def case(name, alternate):
    shell(f"pm clear {app}")
    shell(f"am start -W -n {app}/.MainActivity")
    add = wait("Add Device", lambda: with_text(screen(), "Add Device"))
    tap(add)
    (root / f"start-{name}").touch()
    path = root / f"link-{name}"
    wait("Mac invitation file", path.exists)
    link = path.read_text().strip()
    if alternate:
        enter_link(link)
        wait("unreachable guidance on the Add Device form", lambda: visible(screen(), "Add Device", unreachable))
        print("PASS unreachable address returned to the Add Device form with retry guidance.", flush=True)
    enter_link(link.replace("host=127.0.0.1", "host=10.0.2.2", 1))
    def code_on_phone():
        for node in screen():
            if match := approval.fullmatch(node.get("text", "")):
                return match[1]
        return None
    code = wait("Android pairing confirmation", code_on_phone)
    next_path = root / f"code-{name}.tmp"
    next_path.write_text(code)
    next_path.replace(root / f"code-{name}")
    wait(f"{name} terminal list", lambda: visible(screen(), "Terminals", "1 terminal on your Mac", fixture_title))
    (root / f"done-{name}").touch()
    print(f"PASS {name} connection opened the Android terminal list with the Mac fixture terminal.", flush=True)

def main():
    try:
        case("direct", False)
        case("alternate", True)
    except (RuntimeError, subprocess.TimeoutExpired, ValueError, AttributeError) as error:
        # Avoid including adb's command arguments in a timeout diagnostic.
        if isinstance(error, RuntimeError):
            raise SystemExit(str(error)) from None
        raise SystemExit(f"Android UI check aborted: {type(error).__name__}.") from None

if __name__ == "__main__":
    main()
