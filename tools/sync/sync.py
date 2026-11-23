"""Syncs Real Chess training data from the Vision Pro to the private ChessCoach repo on GitHub.

Copies the game library and coach reports off the headset (over Wi-Fi or cable), writes a progress summary into the
repo, files each new report as a "coach-feedback" issue, and keeps one "training-plan" issue up to date.

Usage: python3 -I tools/sync/sync.py [--no-device] [--dry-run]
"""
import json
import statistics
import subprocess
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEVICE_DIR = ROOT / "build" / "device"
REPO_DIR = ROOT / "build" / "ChessCoach"
REPO = "eman2XR/ChessCoach"
DEVICE = "00008142-0005288C08E0E91C"
BUNDLE = "com.emanuelapple.RealChess"
DEVICECTL = "/Applications/Xcode.app/Contents/Developer/usr/bin/devicectl"
FILES = ["library.json", "reports.json", "game-log.txt", "notebook.json"]
SEVERE = {"mistake", "blunder"}
THEME_TITLES = {
    "hanging_piece": "Loose pieces", "allowed_tactic": "Spotting your opponent's tactics", "allowed_mate": "King safety",
    "back_rank": "Back-rank safety", "missed_tactic": "Finding tactics", "missed_mate": "Finding checkmate",
    "missed_threat": "Answering threats", "undeveloped_pieces": "Developing pieces", "early_queen": "The queen in the opening",
    "endgame_technique": "Endgame technique",
}
APPLE_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)


def run(args, check=True, capture=True, cwd=None):
    try:
        result = subprocess.run(args, check=False, capture_output=capture, text=True, cwd=cwd, timeout=120,
                                stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise SystemExit(f"Command timed out: {' '.join(args)}")
    if check and result.returncode != 0:
        raise SystemExit(f"Command failed: {' '.join(args)}\n{result.stderr.strip()}")
    return result.stdout if capture else ""


def copy_from_device():
    DEVICE_DIR.mkdir(parents=True, exist_ok=True)
    for name in FILES:
        result = subprocess.run([
            DEVICECTL, "device", "copy", "from", "--device", DEVICE, "--domain-type", "appDataContainer",
            "--domain-identifier", BUNDLE, "--source", f"Library/Application Support/RealChess/{name}",
            "--destination", str(DEVICE_DIR / name),
        ], capture_output=True, text=True, timeout=180)
        print(f"  {name}: {'copied' if result.returncode == 0 else 'not on the headset'}")


def game_date(record):
    value = record.get("date", 0)
    if isinstance(value, (int, float)):
        return APPLE_EPOCH.timestamp() + value
    return datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()


def summarize(record):
    mine = [m for m in record["moves"] if m["side"] == record["playerSide"]]
    losses = [m["loss"] for m in mine if m.get("loss") is not None]
    accuracy = statistics.mean(min(100, max(0, 103.1668 * 2.718281828 ** (-0.04354 * l) - 3.1669)) for l in losses) if losses else None
    severe = [m for m in mine if m.get("quality") in SEVERE]
    times = [m["thinkSeconds"] for m in mine if m.get("thinkSeconds") is not None]
    return {
        "date": datetime.fromtimestamp(game_date(record), tz=timezone.utc).strftime("%Y-%m-%d"),
        "source": "chess.com" if record["source"] == "chessCom" else "Real Chess",
        "side": record["playerSide"], "result": record["result"], "opponent": record.get("opponentName", "?"),
        "accuracy": accuracy, "severe": len(severe),
        "quickSevere": sum(1 for m in severe if (m.get("thinkSeconds") or 99) < 6),
        "medianThink": statistics.median(times) if times else None,
        "themes": [t for m in severe for t in m.get("themes", [])],
        "opening": record.get("openingName"),
    }


def mean_or_none(values):
    values = [v for v in values if v is not None]
    return statistics.mean(values) if values else None


def fmt(value, suffix=""):
    return "-" if value is None else f"{value:.0f}{suffix}"


def progress_markdown(games, lessons, reports):
    lines = ["# Progress", "", f"Updated {datetime.now().strftime('%Y-%m-%d %H:%M')}. {len(games)} reviewed games.", ""]
    recent, earlier = games[-10:], games[-20:-10]
    lines += ["## Trend", "", "| | Last 10 games | 10 before that |", "| --- | --- | --- |"]
    lines.append(f"| Accuracy | {fmt(mean_or_none([g['accuracy'] for g in recent]), '%')} | {fmt(mean_or_none([g['accuracy'] for g in earlier]), '%')} |")
    lines.append(f"| Mistakes and blunders per game | {mean_or_none([g['severe'] for g in recent]) or 0:.1f} | {(mean_or_none([g['severe'] for g in earlier]) or 0):.1f} |")
    lines.append(f"| Median seconds per move | {fmt(mean_or_none([g['medianThink'] for g in recent]))} | {fmt(mean_or_none([g['medianThink'] for g in earlier]))} |")
    for side in ("white", "black"):
        sided = [g for g in games if g["side"] == side]
        wins = sum(g["result"] == "win" for g in sided)
        losses = sum(g["result"] == "loss" for g in sided)
        lines.append(f"| Results with {side} (all games) | {wins} wins, {losses} losses | |")
    themes = Counter(t for g in recent for t in g["themes"])
    lines += ["", "## Most common mistakes (last 10 games)", ""]
    lines += [f"- {THEME_TITLES.get(t, t)}: {n}" for t, n in themes.most_common(5)] or ["- None yet"]
    lines += ["", "## Games", "", "| Date | Source | Color | Result | Opponent | Accuracy | Mistakes | Under 6 s | Median think |",
              "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    for g in reversed(games[-40:]):
        lines.append(f"| {g['date']} | {g['source']} | {g['side']} | {g['result']} | {g['opponent']} | {fmt(g['accuracy'], '%')} | {g['severe']} | {g['quickSevere']} | {fmt(g['medianThink'], ' s')} |")
    lines += ["", f"Open lessons: {len(lessons)}. Coach reports filed: {len(reports)}.", ""]
    return "\n".join(lines)


def training_plan(games, lessons):
    recent = games[-15:]
    themes = Counter(t for g in recent for t in g["themes"])
    severe = sum(g["severe"] for g in recent)
    quick = sum(g["quickSevere"] for g in recent)
    lines = ["This issue is rewritten by `tools/sync/sync.py` after every sync. It is the input for the next coaching changes.", "",
             "## What the games show", ""]
    for theme, count in themes.most_common(4):
        lines.append(f"- **{THEME_TITLES.get(theme, theme)}**: {count} times in the last {len(recent)} games")
    if severe:
        lines.append(f"- **Speed**: {quick} of {severe} mistakes and blunders were played in under 6 seconds")
    for side in ("white", "black"):
        sided = [g for g in recent if g["side"] == side]
        if sided:
            lines.append(f"- **With {side}**: {sum(g['result'] == 'win' for g in sided)} wins, {sum(g['result'] == 'loss' for g in sided)} losses")
    lines += ["", "## Lessons waiting on the headset", ""]
    lines += [f"- {l['title']}: {l['summary']}" for l in lessons[:10]] or ["- None"]
    lines += ["", "## Ideas for the coach", "",
              "- [ ] Weight hints and drills toward the top theme above",
              "- [ ] If most mistakes are fast, remind the player to slow down when captures are possible", ""]
    return "\n".join(lines)


def ensure_labels(dry):
    existing = run(["gh", "label", "list", "--repo", REPO, "--json", "name", "--jq", ".[].name"]).split()
    for name, color, description in [
        ("coach-feedback", "d93f0b", "Reported from the headset: advice that didn't make sense"),
        ("training-plan", "0e8a16", "The current training plan built from games"),
    ]:
        if name not in existing and not dry:
            run(["gh", "label", "create", name, "--repo", REPO, "--color", color, "--description", description])


def file_reports(reports, filed, dry):
    for report in reports:
        if report["id"] in filed:
            continue
        line = report.get("coachLine") or ""
        note = report.get("note") or ""
        title = "Coach feedback: " + (note or line or "position flagged")[:70]
        fen = report["fen"]
        moves = report.get("moves", [])
        numbered = " ".join((f"{i // 2 + 1}. " if i % 2 == 0 else "") + m for i, m in enumerate(moves[-16:], start=max(0, len(moves) - 16)))
        body = "\n".join([
            f"Reported {report.get('date', '')} while playing {report['playerSide']}" + (f" in the lesson \"{report['lessonTitle']}\"" if report.get("lessonTitle") else "") + ".",
            "", "**What the coach said**", "", f"> {line or '(nothing yet)'}", "",
            "**What the player said**", "", f"> {note or '(no note)'}", "",
            f"**Position**: `{fen}`", "", f"[Open on lichess](https://lichess.org/analysis/standard/{fen.replace(' ', '_')})", "",
            f"**Recent moves**: {numbered or '(start position)'}",
        ])
        if dry:
            print(f"  would file: {title}")
            continue
        url = run(["gh", "issue", "create", "--repo", REPO, "--title", title, "--body", body, "--label", "coach-feedback"]).strip()
        filed[report["id"]] = url
        print(f"  filed {url}")


def update_plan_issue(body, dry):
    found = run(["gh", "issue", "list", "--repo", REPO, "--label", "training-plan", "--state", "open", "--json", "number", "--jq", ".[0].number"]).strip()
    if dry:
        print("  would update the training plan issue")
    elif found:
        run(["gh", "issue", "edit", found, "--repo", REPO, "--body", body])
        print(f"  updated training plan issue #{found}")
    else:
        url = run(["gh", "issue", "create", "--repo", REPO, "--title", "Training plan", "--body", body, "--label", "training-plan"]).strip()
        print(f"  created {url}")


def main():
    dry = "--dry-run" in sys.argv
    if "--no-device" not in sys.argv:
        print("Copying from the headset")
        copy_from_device()
    library = json.loads((DEVICE_DIR / "library.json").read_text()) if (DEVICE_DIR / "library.json").exists() else {"records": [], "lessons": [], "completedLessonIDs": []}
    reports = json.loads((DEVICE_DIR / "reports.json").read_text()) if (DEVICE_DIR / "reports.json").exists() else []
    records = sorted([r for r in library["records"] if r.get("isReviewed")], key=game_date)
    games = [summarize(r) for r in records]
    done = set(library.get("completedLessonIDs", []))
    lessons = [l for l in library.get("lessons", []) if l["id"] not in done]
    print(f"{len(games)} reviewed games, {len(lessons)} open lessons, {len(reports)} reports")

    if not REPO_DIR.exists():
        run(["gh", "repo", "clone", REPO, str(REPO_DIR)], capture=False)
    else:
        run(["git", "pull", "--quiet"], check=False, cwd=REPO_DIR)
    (REPO_DIR / "data").mkdir(exist_ok=True)
    filed_path = REPO_DIR / "data" / "filed_reports.json"
    filed = json.loads(filed_path.read_text()) if filed_path.exists() else {}

    ensure_labels(dry)
    file_reports(reports, filed, dry)
    update_plan_issue(training_plan(games, lessons), dry)

    (REPO_DIR / "README.md").write_text("# ChessCoach\n\nTraining data for Real Chess: [progress](progress.md), the training plan issue, and coach feedback issues filed from the headset.\n")
    (REPO_DIR / "progress.md").write_text(progress_markdown(games, lessons, reports))
    (REPO_DIR / "data" / "games.json").write_text(json.dumps(games, indent=1))
    filed_path.write_text(json.dumps(filed, indent=1))
    if dry:
        print("Dry run: nothing committed")
        return
    run(["git", "add", "-A"], cwd=REPO_DIR)
    if run(["git", "status", "--porcelain"], cwd=REPO_DIR).strip():
        try:
            run(["git", "commit", "--quiet", "-m", f"Sync {datetime.now().strftime('%Y-%m-%d %H:%M')}"], cwd=REPO_DIR)
            run(["git", "push", "--quiet", "-u", "origin", "HEAD"], cwd=REPO_DIR)
            print("Pushed progress to GitHub")
        except SystemExit as problem:
            print(f"{problem}. The issues are updated; commit progress.md by hand in {REPO_DIR} (git commit, then git push).")
    else:
        print("No changes")


if __name__ == "__main__":
    sys.stdout.reconfigure(line_buffering=True)
    main()
