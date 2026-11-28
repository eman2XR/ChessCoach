"""Plays through Real Chess in the visionOS simulator, the way a person would, for walkthroughs and testing.

A UI test (RealChessUITests/DriverTests) taps real buttons and types into real fields; a simulator-only bridge in
the app plays chess moves, since pieces can't be dragged in the simulator, and writes the game's state as text.

Usage (from the repository root):
  python3 -I tools/sim/drive.py reset [--fresh]   stop the app; --fresh also deletes it and all its data
  python3 -I tools/sim/drive.py serve [--args "-RealChessKeepMainWindow YES"]   run the driver (as a background job)
  python3 -I tools/sim/drive.py ready             wait until the app is up and the driver answers
  python3 -I tools/sim/drive.py shot NAME          screenshot, saved as build/sim/walk/NAME.png and NAME-small.png
  python3 -I tools/sim/drive.py tree               what's on screen: buttons, text, fields
  python3 -I tools/sim/drive.py scroll             scroll the main window's list down (scrollup to go back)
  python3 -I tools/sim/drive.py tap "Label"        tap the button or link with exactly this label
  python3 -I tools/sim/drive.py tapc "part"        tap the first button whose label contains this text
  python3 -I tools/sim/drive.py type "text"        type into the chess.com username field, or the goals field when the coach asks for goals
  python3 -I tools/sim/drive.py move e2e4          play your move (engine notation: from square, to square)
  python3 -I tools/sim/drive.py state              the board, whose turn, the level and what the coach said
  python3 -I tools/sim/drive.py finish win         end the current game as a win, loss or draw (test hook)
  python3 -I tools/sim/drive.py wait 3             wait some seconds
  python3 -I tools/sim/drive.py stop
"""
import json
import os
import re
import subprocess
import sys
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEVICE = os.environ.get("REALCHESS_SIM", "E7A46E38-7298-438A-9C81-5AED36828A00")
SIMCTL = "/Applications/Xcode.app/Contents/Developer/usr/bin/simctl"
BUNDLE = "com.emanuelapple.RealChess"
SHARED = Path("/tmp/realchess-sim")
WALK = ROOT / "build/sim/walk"
# The coach panel's buttons and its More menu, which the app presses by name (see SimulatorBridge.panelButtons).
PANEL_BUTTONS = {"Study my games", "I don't play on chess.com", "Skip for now", "Continue", "Let's start", "Hint", "Undo", "New",
                 "Replay the last move", "Show answer", "Next example", "Next lesson", "Play on", "End lesson", "Next",
                 "Today, lessons and settings", "Stop losing pieces", "Spot forks and pins", "Checkmate patterns",
                 "Start games well", "Finish games well", "Stop rushing moves", "Resign this game", "Play the next tournament round"}


def send(action, argument="", timeout=40):
    command_id = uuid.uuid4().hex[:8]
    (SHARED / "command.json").write_text(json.dumps({"id": command_id, "action": action, "argument": argument}))
    result = SHARED / f"result-{command_id}.txt"
    deadline = time.time() + timeout
    while time.time() < deadline:
        if result.exists():
            text = result.read_text()
            result.unlink()
            return text
        time.sleep(0.2)
    return "no answer from the driver; is it running? (reset, then serve in the background, then ready)"


def compact_tree(tree):
    """Only the parts a person would see: buttons, links, text and fields, with their labels."""
    out, seen = [], set()
    for line in tree.splitlines():
        kind = re.match(r"^\s*(Button|StaticText|TextField|SecureTextField|Link|Cell|Switch|Toggle|Slider|MenuItem|Tab|Image|Other|NavigationBar), ", line)
        if not kind:
            continue
        label = re.search(r"label: '(.*?)'(?:, [A-Z]|$)", line)
        placeholder = re.search(r"placeholderValue: '(.*?)'(?:, |$)", line)
        value = re.search(r"value: (.*?)(?:, [A-Z]|$)", line)
        text = label.group(1) if label else (f"[{placeholder.group(1)}]" if placeholder else "")
        if not text or (kind.group(1) in ("Image", "Other") and kind.group(1) != "Other"):
            continue
        item = f"{kind.group(1)}: {text}"
        if value and kind.group(1) in ("Switch", "Toggle", "Slider", "TextField"):
            item += f" = {value.group(1)}"
        if ", Disabled" in line:
            item += " (disabled)"
        if item not in seen:
            seen.add(item)
            out.append(item)
    return "\n".join(out)


def shot(name):
    WALK.mkdir(parents=True, exist_ok=True)
    full = WALK / f"{name}.png"
    subprocess.run([SIMCTL, "io", DEVICE, "screenshot", str(full)], capture_output=True)
    small = WALK / f"{name}-small.png"
    try:
        from PIL import Image
        image = Image.open(full)
        image.thumbnail((1600, 1600))
        image.save(small)
    except Exception:
        small = full
    return f"saved {small} (full size {full})"


def reset(fresh):
    SHARED.mkdir(exist_ok=True)
    for item in SHARED.iterdir():
        item.unlink()
    subprocess.run([SIMCTL, "terminate", DEVICE, BUNDLE], capture_output=True)
    # Settings written from outside the app would leak into the walkthrough.
    subprocess.run([SIMCTL, "spawn", DEVICE, "defaults", "delete", BUNDLE], capture_output=True)
    if fresh:
        subprocess.run([SIMCTL, "uninstall", DEVICE, BUNDLE], capture_output=True)
    return "reset" + (" to a fresh install" if fresh else "")


def serve(arguments):
    """Runs the driver in the foreground until it is told to stop; start it as a background job."""
    env = dict(os.environ, TEST_RUNNER_DRIVER_ARGS=arguments)
    with open(ROOT / "build/sim/driver.log", "w") as log:
        subprocess.run(["xcodebuild", "test-without-building", "-project", str(ROOT / "RealChess.xcodeproj"), "-scheme", "RealChess",
                        "-destination", f"platform=visionOS Simulator,id={DEVICE}", "-derivedDataPath", str(ROOT / "build/DerivedDataSim"),
                        "-only-testing:RealChessUITests/DriverTests/testDrive"], stdout=log, stderr=log, env=env)
    return "the driver stopped"


def ready():
    deadline = time.time() + 240
    while time.time() < deadline:
        if (SHARED / "driver-ready.txt").exists():
            time.sleep(6)
            return "the app is running; the driver is ready"
        time.sleep(1)
    return "the driver didn't start; see build/sim/driver.log"


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return
    action, rest = sys.argv[1], sys.argv[2:]
    if action == "reset":
        print(reset("--fresh" in rest))
    elif action == "serve":
        print(serve(rest[rest.index("--args") + 1] if "--args" in rest else ""))
    elif action == "ready":
        print(ready())
    elif action == "shot":
        print(shot(rest[0] if rest else time.strftime("%H%M%S")))
    elif action == "tree":
        print(compact_tree(send("tree")))
    elif action in ("scroll", "scrollup"):
        print(send("scroll" if action == "scroll" else "scrollUp"))
        time.sleep(1)
    elif action in ("tap", "tapc"):
        label = rest[0] if rest else ""
        if action == "tap" and label in PANEL_BUTTONS:
            # Simulator taps don't reach the coach panel in the board's volume, so the app presses it by name.
            result = SHARED / "press-result.txt"
            if result.exists():
                result.unlink()
            (SHARED / "press.txt").write_text(label)
            deadline = time.time() + 6
            while not result.exists() and time.time() < deadline:
                time.sleep(0.2)
            print(result.read_text() if result.exists() else "the app didn't pick it up; is the board open?")
        else:
            print(send({"tap": "tap", "tapc": "tapContains"}[action], label))
        time.sleep(1.5)
    elif action == "type":
        # The simulator can't type into a field on the board, so the app's test bridge fills in the username field.
        (SHARED / "type.txt").write_text(rest[0] if rest else "")
        deadline = time.time() + 5
        while (SHARED / "type.txt").exists() and time.time() < deadline:
            time.sleep(0.2)
        print("typed into the username field" if not (SHARED / "type.txt").exists() else "the app didn't pick it up")
    elif action == "move":
        result = SHARED / "move-result.txt"
        if result.exists():
            result.unlink()
        (SHARED / "move.txt").write_text(rest[0])
        deadline = time.time() + 10
        while not result.exists() and time.time() < deadline:
            time.sleep(0.2)
        print(result.read_text() if result.exists() else "the app didn't pick up the move; is the board open?")
        time.sleep(4)
        print((SHARED / "state.txt").read_text() if (SHARED / "state.txt").exists() else "")
    elif action == "finish":
        # Ends the current game with win, loss or draw, through the normal saving (a simulator-only test hook).
        (SHARED / "finish.txt").write_text(rest[0] if rest else "win")
        time.sleep(4)
        print((SHARED / "state.txt").read_text() if (SHARED / "state.txt").exists() else "")
    elif action == "milestone":
        # Awards a chess.com rating milestone (a simulator-only test hook).
        (SHARED / "milestone.txt").write_text(rest[0] if rest else "1200")
        time.sleep(3)
        print((SHARED / "state.txt").read_text() if (SHARED / "state.txt").exists() else "")
    elif action == "state":
        print((SHARED / "state.txt").read_text() if (SHARED / "state.txt").exists() else "no state yet; is the board open?")
    elif action == "wait":
        time.sleep(float(rest[0]) if rest else 2)
        print("waited")
    elif action == "stop":
        print(send("quit", timeout=10))
    else:
        print(__doc__)


if __name__ == "__main__":
    main()
