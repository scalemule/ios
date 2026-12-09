"""Measure blank photo intervals in the signed-in swipe test's Xcode recording.

Run with an xcresult bundle and a test identifier. Requires Xcode and ffmpeg.
The swipes should show distinct, visibly textured public photos. A uniformly
dark scene needs visual inspection before interpreting a flagged interval.
"""
import argparse
import itertools
import json
import subprocess
import tempfile
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("result")
parser.add_argument("test", help="XCTest identifier, e.g. FeedTests/testLiveSwipes()")
parser.add_argument("--swipes", "--count", type=int, default=6)
parser.add_argument("--activity-prefix", help="Measure each named XCTest activity through its last recorded child action")
parser.add_argument("--directions", help="Expected swipe sequence, e.g. UUUUUUDDDDDD")
parser.add_argument("--require-device", action="store_true")
parser.add_argument("--max-blank-ms", type=int, default=250)
args = parser.parse_args()
common = ["--path", args.result, "--test-id", args.test]
if args.swipes < 1 or args.max_blank_ms < 0:
    parser.error("Supply at least one swipe and a nonnegative blank interval.")
details = json.loads(subprocess.check_output(
    ["xcrun", "xcresulttool", "get", "test-results", "test-details", *common]
))
if details["testResult"] != "Passed":
    raise SystemExit("The selected swipe test must have passed.")
if args.require_device and (len(details["devices"]) != 1 or details["devices"][0]["platform"] != "iOS"):
    raise SystemExit("Record the swipe test on a physical iPhone.")
activity = json.loads(subprocess.check_output(
    ["xcrun", "xcresulttool", "get", "test-results", "activities", *common]
))

def activities(rows):
    for row in rows:
        yield row
        yield from activities(row.get("childActivities", []))

runs = activity["testRuns"]
if len(runs) != 1:
    raise SystemExit("Select one test run on one device.")
rows = list(activities(runs[0]["activities"]))
if args.activity_prefix:
    if args.directions:
        parser.error("Choose named activities or a swipe sequence.")
    intervals = []
    for row in rows:
        if row["title"].startswith(args.activity_prefix):
            children = row.get("childActivities", [])
            if len(children) < 2:
                raise SystemExit("Record at least two child actions to delimit each activity.")
            intervals.append((row["title"], children[0]["startTime"], children[-1]["startTime"]))
else:
    swipes = [r for r in rows if r["title"].startswith(("Swipe up ", "Swipe down "))]
    directions = "".join("U" if r["title"].startswith("Swipe up ") else "D" for r in swipes)
    if args.directions and args.directions != directions:
        raise SystemExit("The recorded swipe directions do not match the required sequence.")
    intervals = [(f"Swipe {i + 1} ({directions[i]})", row["startTime"],
                  swipes[i + 1]["startTime"] if i + 1 < len(swipes) else None)
                 for i, row in enumerate(swipes)]
if len(intervals) != args.swipes:
    raise SystemExit(f"Expected {args.swipes} measured intervals, found {len(intervals)}.")
with tempfile.TemporaryDirectory() as folder:
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", *common,
                    "--output-path", folder, "--filter", "*.mp4"], stdout=subprocess.DEVNULL, check=True)
    entries = json.loads((Path(folder) / "manifest.json").read_text())
    recordings = [a for entry in entries for a in entry["attachments"]]
    if len(recordings) != 1:
        raise SystemExit("Keep the screen recording in the scheme's test attachments.")
    recording = recordings[0]
    # Exclude the action rail, byline and tab bar. A spinner occupies under 1%
    # of this region, while a real photo varies in brightness across the panel.
    samples = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(Path(folder) / recording["exportedFileName"]),
        "-vf", "crop=iw*0.64:ih*0.48:iw*0.08:ih*0.2,scale=32:32,format=gray,fps=30",
        "-f", "rawvideo", "-",
    ])
start = recording["timestamp"]
frames = []
for offset in range(0, len(samples), 1024):
    pixels = sorted(samples[offset:offset + 1024])
    frames.append(pixels[960] - pixels[40] < 12 and pixels[960] < 45)
worst = 0
for label, timestamp, end in intervals:
    first = round((timestamp - start) * 30)
    # Xcode's variable-frame-rate recording can end during the final XCTest assertion.
    stop = min(round((end - start) * 30), len(frames)) if end is not None else len(frames)
    if not 0 <= first < stop <= len(frames):
        raise SystemExit("Swipe timestamp falls outside the recording.")
    interval = frames[first:stop]
    if len(interval) < 24:
        raise SystemExit(f"Insufficient footage for {label}.")
    runs = [sum(1 for _ in group) for blank, group in itertools.groupby(interval) if blank]
    duration = round(1000 * max(runs, default=0) / 30)
    worst = max(worst, duration)
    print(f"{label}: {duration} ms longest blank interval")
if worst > args.max_blank_ms:
    raise SystemExit(f"Feed exceeded {args.max_blank_ms} ms.")
