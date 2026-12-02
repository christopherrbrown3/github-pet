#!/usr/bin/env python3
"""#179 native flash evidence: export the incident marker's Core Animation frames with the QA runner's
`incident-marker-frames` action (no screen capture, no permission prompt), then check every case:

- composites (helmet loop on top): Stream C's flash-check.swift (@082a488), per pixel, area limit;
- marker-only cases: scripts/incident-marker-flash-cells.swift, <= 2 flashes/s per 8 pt cell, on the design probe's
  grid (from the art's top left, half-cell steps) and on every cell placement (1 px steps).

Frames are Core Animation sampled at --fps on model time, not the frames a display delivered; the report says so.
Frames are deleted after each case; only the report is kept.

    python3 -I scripts/incident-marker-frames.py --work <scratch dir> --binary <isolated.app/Contents/MacOS/GitHubPet>
        [--skin all] [--size all] [--appearance all] [--fps 30] [--scale 1|2] [--report <file>]

Never pass the production app: the action refuses the production bundle ID.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

FLASH_CHECK_COMMIT = "082a488"


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--work", required=True)
    p.add_argument("--binary", required=True, help="main executable of an isolated app bundle")
    p.add_argument("--skin", default="all")
    p.add_argument("--size", default="all")
    p.add_argument("--appearance", default="all")
    p.add_argument("--tier", default="all")
    p.add_argument("--timeline", default="all")
    p.add_argument("--fps", type=float, default=30)
    p.add_argument("--scale", type=float, help="pixels per point (default: 2 below 256 pt, 1 at 256 pt)")
    p.add_argument("--report")
    a = p.parse_args()
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    work = os.path.abspath(a.work)
    binary = Path(a.binary).resolve()
    head = run(["git", "-C", root, "rev-parse", "HEAD"], check=True).stdout.strip()
    try:
        with (binary.parent.parent / "Info.plist").open("rb") as metadata:
            info = plistlib.load(metadata)
        if binary.parent.name != "MacOS" or info.get("CFBundleExecutable") != binary.name:
            sys.exit("--binary must be the main executable of a stamped app bundle")
        revision = info.get("GitHubPetSourceRevision")
        if revision != head:
            sys.exit(f"binary source revision {revision!r} does not match checkout {head}")
        with binary.open("rb") as executable:
            hasher = hashlib.sha256()
            for chunk in iter(lambda: executable.read(1024 * 1024), b""):
                hasher.update(chunk)
            digest = hasher.hexdigest()
    except (OSError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit(f"cannot verify app bundle provenance: {error}")
    os.makedirs(os.path.join(work, "bin"), exist_ok=True)
    source = run(["git", "-C", root, "show", f"{FLASH_CHECK_COMMIT}:docs/design/incidents/179/flash-check.swift"])
    if source.returncode:
        sys.exit(f"need {FLASH_CHECK_COMMIT} locally (git fetch origin research/179-flash-check): {source.stderr}")
    open(os.path.join(work, "bin", "flash-check.swift"), "w").write(source.stdout)
    flash = os.path.join(work, "bin", "flash-check")
    cells = os.path.join(work, "bin", "cells")
    for src, out in [(os.path.join(work, "bin", "flash-check.swift"), flash),
                     (os.path.join(root, "scripts", "incident-marker-flash-cells.swift"), cells)]:
        built = run(["swiftc", "-O", "-o", out, src])
        if built.returncode:
            sys.exit(built.stderr)

    def values(choice, every):
        return every if choice == "all" else [choice]

    rows = []
    for skin in values(a.skin, ["mona-pet-v1", "little-chris-v1"]):
        for size in values(a.size, ["64", "128", "256"]):
            for appearance in values(a.appearance, ["light", "dark"]):
                out = os.path.join(work, "out")
                shutil.rmtree(out, ignore_errors=True)
                scenario = os.path.join(work, "scenario.json")
                step = {"action": "incident-marker-frames", "skin": skin, "size": size, "appearance": appearance,
                        "tier": a.tier, "timeline": a.timeline, "fps": a.fps, "layers": "both", "label": "frames"}
                if a.scale is not None:
                    step["scale"] = a.scale
                json.dump({"name": "incident-marker-frames", "steps": [step]}, open(scenario, "w"))
                exported = run([binary, "--simulate-monitoring-scope", "--qa-scenario", scenario, "--qa-output", out], timeout=3600)
                manifest_path = os.path.join(out, "step-01-frames-frames.json")
                if exported.returncode or not os.path.exists(manifest_path):
                    sys.exit(f"export failed for {skin} {size} {appearance}: {exported.stderr[-2000:]}")
                manifest = json.load(open(manifest_path))
                names = sorted(os.listdir(out))
                for case in manifest["cases"]:
                    folder = os.path.join(work, "case")
                    shutil.rmtree(folder, ignore_errors=True)
                    os.makedirs(folder)
                    frames = [n for n in names if n.startswith(case["prefix"]) and n.endswith(".png")]
                    if len(frames) != case["frames"]:
                        sys.exit(f"{case['name']}: {len(frames)} frames, manifest says {case['frames']}")
                    for n in frames:
                        os.rename(os.path.join(out, n), os.path.join(folder, n))
                    loop = ["--loop"] if case["loop"] else []
                    fps = str(case["fps"])
                    if case["mascot"]:
                        r = run([flash, folder, fps, str(case["widthPt"]), str(case["heightPt"])] + loop)
                        rows.append(("area", case, json.loads(r.stdout) if r.stdout.strip() else None))
                    else:
                        x, y = (int(round(v)) for v in case["artOriginPx"])
                        for grid, extra in [("design-grid", ["--origin-px", f"{x},{y}"]), ("every-cell", ["--step-px", "1"])]:
                            r = run([cells, folder, fps, str(case["pxPerPt"])] + loop + extra)
                            rows.append((grid, case, json.loads(r.stdout) if r.stdout.strip() else None))
                    shutil.rmtree(folder)
                shutil.rmtree(out, ignore_errors=True)
                print(f"{skin} {size} {appearance}: {len(manifest['cases'])} cases, {manifest['frames']} frames", flush=True)

    lines = [
        f"#179 native incident-marker flash evidence @{head}: QA runner action incident-marker-frames (IncidentMarkerLayers,",
        "installed by IncidentMarkerLayerView.play from IncidentMarkerDriver, frozen layer clock, CALayer.render(in:)).",
        f"App source revision: {revision}; executable SHA-256: {digest}.",
        f"Scale: {'%g px/pt' % a.scale if a.scale is not None else 'default (2 px/pt below 256 pt, 1 at 256 pt)'}.",
        f"Cadence: Core Animation presentation SAMPLED at {a.fps:g} fps on model time. This is not the delivered desktop cadence,",
        "which is not measured here (display, window server and preferredFrameRateRange decide it).",
        f"area: Stream C flash-check.swift @{FLASH_CHECK_COMMIT} on composites (background, marker, helmet loop on top); pass = over-limit",
        "area <= 25% of the 341x256 reference field. design-grid / every-cell: scripts/incident-marker-flash-cells.swift on",
        "marker-only frames, max general and red flashes per 1 s window per 8 pt cell, design limit 2/s (WCAG 3/s); design-grid",
        "starts at the art's top left with half-cell steps (the design probe), every-cell checks every placement (1 px steps).",
        "",
    ]
    body, summary = [], {}
    for kind, case, r in rows:
        name = case["name"]
        if r is None:
            body.append(f"{kind} {name}: NO RESULT")
            summary.setdefault(kind, {"cases": 0, "pass": 0, "worst": (0, 0), "missing": 0})["missing"] += 1
            continue
        s = summary.setdefault(kind, {"cases": 0, "pass": 0, "worst": (0, 0), "missing": 0})
        s["cases"] += 1
        if kind == "area":
            g, red = r["maxGeneralFlashes"], r["maxRedFlashes"]
            ok = r["passes"]
            body.append(f"area {name} @{case['fps']:g} fps: general {g}, red {red}, flashing {100 * r['maxFlashingFieldFraction']:.2f}%, "
                        f"over {100 * r['maxOverLimitFieldFraction']:.2f}% {'PASS' if ok else 'FAIL'}")
        else:
            g, red = r["maxGeneralPerCell"], r["maxRedPerCell"]
            ok = r["passes"]
            body.append(f"{kind} {name} @{case['fps']:g} fps: general {g}/s, red {red}/s per 8 pt cell "
                        f"(limit 2, WCAG 3) {'PASS' if ok else 'OVER DESIGN LIMIT' + (' AND WCAG' if max(g, red) > 3 else '')}")
        s["pass"] += 1 if ok else 0
        s["worst"] = (max(s["worst"][0], g), max(s["worst"][1], red))
    for kind, s in sorted(summary.items()):
        lines.append(f"SUMMARY {kind}: {s['cases']} cases, {s['pass']} pass, {s['cases'] - s['pass']} not, {s['missing']} without result; "
                     f"worst general {s['worst'][0]}, red {s['worst'][1]}")
    report = "\n".join(lines + [""] + sorted(body)) + "\n"
    path = a.report or os.path.join(work, "report.txt")
    open(path, "w").write(report)
    print("\n".join(l for l in lines if l.startswith("SUMMARY")))
    print(f"report: {path}")
    return 0 if summary and all(s["cases"] and s["pass"] == s["cases"] and not s["missing"] for s in summary.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
