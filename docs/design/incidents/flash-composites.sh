#!/bin/sh
# Renders full-cadence PNG composites of the incident marker (render-incident-preview.swift, mode
# "frames") and runs Stream C's flash-check.swift (research/179-flash-check @082a488) on each case.
# Frames stay in <work-dir> and are deleted after each skin and size; only the report is written to
# docs/design/incidents/previews/flash-check-report.txt.
#
# Usage: sh docs/design/incidents/flash-composites.sh <repo-root> <work-dir>
# Needs commit 082a488 locally (git fetch origin research/179-flash-check).
set -eu
root=$(cd "$1" && pwd)
work=$2
flash_commit=082a488
mkdir -p "$work/bin"
git -C "$root" show "$flash_commit:docs/design/incidents/179/flash-check.swift" > "$work/bin/flash-check.swift"
swiftc -O -o "$work/bin/flash-check" "$work/bin/flash-check.swift"
swiftc -O -o "$work/bin/render" "$root/docs/design/incidents/render-incident-preview.swift"
"$work/bin/flash-check" --self-test > "$work/self-test.txt"
: > "$work/results.tsv"
for skin in mona-pet-v1 little-chris-v1; do
    for size in 64 128 256; do
        rm -rf "$work/frames"
        "$work/bin/render" "$root" "$work/out" frames "$work/frames" "$skin" "$size"
        # name fps width height loop -> name <json>
        awk -v dir="$work/frames" '{ print dir, $1, $2, $3, $4, $5 }' "$work/frames/index.tsv" |
            xargs -P 8 -L 1 sh -c '
                flag=""; [ "$6" = 1 ] && flag=--loop
                json=$("$0" "$1/$2" "$3" "$4" "$5" $flag 2>/dev/null || true)
                printf "%s\t%s\t%s\n" "$2" "$3" "$json"' "$work/bin/flash-check" >> "$work/results.tsv"
    done
done
rm -rf "$work/frames"
python3 -I - "$work/results.tsv" "$work/self-test.txt" "$root/docs/design/incidents/previews/flash-check-report.txt" "$flash_commit" <<'EOF'
import json, sys
results, selftest, out, commit = sys.argv[1:]
rows = []
for line in open(results):
    name, fps, payload = line.rstrip("\n").split("\t")
    rows.append((name, float(fps), json.loads(payload) if payload else None))
rows.sort()
missing = [r[0] for r in rows if r[2] is None]
lines = [
    f"flash-check.swift @{commit} (Stream C) on full-cadence composites from render-incident-preview.swift (mode frames).",
    "Each case is one panel at its native size (1x at 256 pt, 2x below) over the panel background with the incident helmet loop,",
    "the marker clipped like the native one. join-h<ms>: 0.5 s of mascot alone, a new incident's 6 s burst at 30 fps, then two ambient",
    "loops held at 10 fps on the 30 fps cadence; helmet loop offset <ms>. entry-h0: 0.5 s static frame, the 600 ms static->ambient entry",
    "at 30 fps, then two ambient loops. loop-f<n>: one ambient loop at 10 fps with --loop (seam included), helmet frame n held.",
    "Columns: general = max general flashes per 1 s window at any pixel; red = max red flashes; flashing = largest share of the",
    "341x256 reference field with any flash in a window; over = share with more than 3 flashes (pass needs <= 25%).",
    "",
    "self-test: " + "; ".join(l.strip() for l in open(selftest) if l.strip()),
]
body = []
worst = {"general": 0, "red": 0, "flashing": 0.0, "over": 0.0}
for name, fps, r in rows:
    if r is None:
        body.append(f"{name}: NO RESULT")
        continue
    worst["general"] = max(worst["general"], r["maxGeneralFlashes"])
    worst["red"] = max(worst["red"], r["maxRedFlashes"])
    worst["flashing"] = max(worst["flashing"], r["maxFlashingFieldFraction"])
    worst["over"] = max(worst["over"], r["maxOverLimitFieldFraction"])
    body.append(f"{name} @{fps:g} fps: general {r['maxGeneralFlashes']}, red {r['maxRedFlashes']}, flashing {100 * r['maxFlashingFieldFraction']:.2f}%, over {100 * r['maxOverLimitFieldFraction']:.2f}% {'PASS' if r['passes'] else 'FAIL'}")
fails = [r for r in rows if r[2] is not None and not r[2]["passes"]]
summary = (f"SUMMARY {len(rows)} cases, {len(rows) - len(fails) - len(missing)} PASS, {len(fails)} FAIL, {len(missing)} without result; "
           f"worst general {worst['general']}, red {worst['red']}, flashing area {100 * worst['flashing']:.2f}%, over-limit area {100 * worst['over']:.2f}%")
open(out, "w").write("\n".join(lines + [summary, ""] + body) + "\n")
print(summary)
sys.exit(1 if fails or missing else 0)
EOF
