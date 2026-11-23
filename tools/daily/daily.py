"""The daily lesson pipeline: fetch the player's chess.com games, review them with Stockfish, and publish a lesson
written from them to GitHub, where the Vision Pro app reads it.

  python3 tools/daily/daily.py fetch              download the last two months of games
  python3 tools/daily/daily.py report             review new games and summarize the mistakes for lesson writing
  python3 tools/daily/daily.py puzzles THEME RATING [COUNT]   bundled Lichess puzzles on a theme
  python3 tools/daily/daily.py check LESSON.json  verify every position of a lesson with Stockfish
  python3 tools/daily/daily.py publish LESSON.json   verify, then upload the lesson and update the index
  python3 tools/daily/daily.py history            lessons already published
"""
import base64
import json
import os
import subprocess
import sys
import urllib.request
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "build/daily"
USER = "eman2xr"
REPO = "eman2XR/ChessCoach"
LESSON_DIR = "lessons"
PACKAGE = ROOT / "Packages/CoachCore"
ENV = {**os.environ, "DEVELOPER_DIR": "/Applications/Xcode4.app/Contents/Developer"}


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "RealChess daily lessons (personal use)"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def fetch():
    WORK.mkdir(parents=True, exist_ok=True)
    archives = json.loads(get(f"https://api.chess.com/pub/player/{USER}/games/archives"))["archives"]
    pgn = []
    for url in archives[-2:]:
        pgn.append(get(url + "/pgn").decode("utf-8"))
    (WORK / "games.pgn").write_text("\n\n".join(pgn))
    print(f"Downloaded {sum(text.count('[Event ') for text in pgn)} games from {len(archives[-2:])} months")
    copy_notebook()


def copy_notebook():
    """Copies the coach's notebook from the headset, when it's reachable: what the player told the coach, how
    their lessons went and which positions are due again."""
    devicectl = "/Applications/Xcode.app/Contents/Developer/usr/bin/devicectl"
    result = subprocess.run([devicectl, "device", "copy", "from", "--device", "00008142-0005288C08E0E91C",
                             "--domain-type", "appDataContainer", "--domain-identifier", "com.emanuelapple.RealChess",
                             "--source", "Library/Application Support/RealChess/notebook.json",
                             "--destination", str(WORK / "notebook.json")],
                            capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)
    if result.returncode != 0:
        print("The headset isn't reachable; using the last notebook copy, if any.")
        return
    notebook = json.loads((WORK / "notebook.json").read_text())
    print(f"Notebook: {len(notebook.get('notes', []))} notes, {len(notebook.get('attempts', []))} lesson attempts, "
          f"{len(notebook.get('revisits', []))} positions scheduled again")
    for note in notebook.get("notes", [])[-10:]:
        print(f"  [{note['kind']}] {note['text']}")


def lab(*args, timeout=3600):
    """Runs CoachLab, built beforehand with `swift build` in Packages/CoachCore."""
    binary = PACKAGE / ".build/debug/CoachLab"
    if not binary.exists():
        raise SystemExit("Build CoachLab first: cd Packages/CoachCore && swift build")
    return subprocess.run([str(binary), *args], cwd=PACKAGE, env=ENV, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)


def report():
    result = lab("--user", USER, "--limit", "60", "--mistakes-report", str(WORK / "games.pgn"), str(WORK / "reviewed.json"), str(WORK / "report.json"))
    print(result.stdout.strip().splitlines()[-1] if result.stdout.strip() else result.stderr[-2000:])
    data = json.loads((WORK / "report.json").read_text())
    games, mistakes = data["games"], data["mistakes"]
    now = datetime.now(timezone.utc)
    recent = [g for g in games if datetime.fromisoformat(g["date"].replace("Z", "+00:00")) > now - timedelta(days=7)]
    by_class = defaultdict(list)
    for g in games:
        by_class[g["timeClass"]].append(g)
    print(f"\n{len(games)} games in the last two months, {len(recent)} in the last 7 days")
    for time_class, items in sorted(by_class.items(), key=lambda kv: -len(kv[1])):
        results = Counter(g["result"] for g in items)
        accuracies = [g["accuracy"] for g in items if g["accuracy"] >= 0]
        rating = items[-1]["playerRating"]
        print(f"  {time_class}: {len(items)} games, {results['win']}W {results['loss']}L {results['draw']}D, "
              f"accuracy {sum(accuracies) / max(1, len(accuracies)):.0f}%, rating now {rating}")
    themes = defaultdict(Counter)
    fast = defaultdict(Counter)
    for m in mistakes:
        primary = m["themes"][0] if m["themes"] else "other"
        themes[m["timeClass"]][primary] += 1
        if 0 <= m["thinkSeconds"] < 5:
            fast[m["timeClass"]][primary] += 1
    print("\nMain theme of each mistake or blunder, by game length (fast = under 5 seconds):")
    for time_class, counter in themes.items():
        print(f"  {time_class}: " + ", ".join(f"{t} {c} ({fast[time_class][t]} fast)" for t, c in counter.most_common()))
    print(f"\nFull details, including positions, refutations and the coach's wording: {WORK / 'report.json'}")
    print("Published so far:")
    history()


def puzzles(theme, rating, count=8):
    bank = json.loads((PACKAGE / "Sources/CoachCore/Resources/Knowledge/puzzles.json").read_text())
    pool = sorted((p for p in bank if p["theme"] == theme), key=lambda p: abs(p["rating"] - int(rating)))
    for p in pool[: int(count)]:
        print(json.dumps({k: p[k] for k in ("id", "rating", "fen", "line", "lichessThemes")} | ({"mateIn": p["mateIn"]} if "mateIn" in p else {})))


def check(path):
    result = lab("--verify-lesson", str(Path(path).resolve()), timeout=900)
    print(result.stdout.strip() or result.stderr[-2000:])
    return result.returncode == 0


def gh_json(path):
    result = subprocess.run(["gh", "api", f"repos/{REPO}/contents/{path}"], capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
    if result.returncode != 0:
        return None
    return json.loads(result.stdout)


def gh_put(path, content, message, sha=None):
    args = ["gh", "api", "-X", "PUT", f"repos/{REPO}/contents/{path}", "-f", f"message={message}",
            "-f", f"content={base64.b64encode(content.encode()).decode()}"]
    if sha:
        args += ["-f", f"sha={sha}"]
    result = subprocess.run(args, capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
    if result.returncode != 0:
        raise SystemExit(f"Upload of {path} failed: {result.stderr.strip()}")


def published():
    existing = gh_json(f"{LESSON_DIR}/index.json")
    if not existing:
        return [], None
    return json.loads(base64.b64decode(existing["content"])), existing["sha"]


def history():
    index, _ = published()
    for item in index:
        print(f"  {item['date']}  {item['title']}  ({item.get('theme', '')})")
    if not index:
        print("  none yet")


def publish(path):
    lesson = json.loads(Path(path).read_text())
    for key in ("id", "title", "category", "concept", "goal", "fen", "solution", "explanation", "minRating", "maxRating"):
        if key not in lesson:
            raise SystemExit(f"The lesson is missing '{key}'")
    if not check(path):
        raise SystemExit("Not published: the lesson failed verification")
    file = f"{LESSON_DIR}/{lesson['id']}.json"
    existing = gh_json(file)
    gh_put(file, json.dumps(lesson, indent=1, ensure_ascii=False) + "\n", f"Daily lesson: {lesson['title']}",
           existing["sha"] if existing else None)
    index, sha = published()
    index = [item for item in index if item["id"] != lesson["id"]]
    index.append({"id": lesson["id"], "date": lesson.get("date", datetime.now().strftime("%Y-%m-%d")), "title": lesson["title"],
                  "summary": lesson.get("summary", lesson["goal"]), "theme": lesson.get("theme", ""), "file": file})
    gh_put(f"{LESSON_DIR}/index.json", json.dumps(index, indent=1, ensure_ascii=False) + "\n", f"Index: {lesson['title']}", sha)
    print(f"Published {file}")


if __name__ == "__main__":
    command, *rest = sys.argv[1:] or ["help"]
    {"fetch": fetch, "report": report, "puzzles": puzzles, "check": check, "publish": publish, "history": history}.get(
        command, lambda *_: print(__doc__))(*rest)
