#!/usr/bin/env python3
"""#179 incident-marker CPU: a candidate build against Beta 8, by Stream A's method.

Retired instructions of the app process (proc_pid_rusage) over monotonic wall time, after a 25 s warm-up,
in 60 s windows (about 6 s for the burst), in alternating rounds (the order reverses every other round),
reporting medians. Each window also records the app's CPU time and WindowServer's CPU time
(`ps -o cputime`), since Core Animation work lands in WindowServer, not in the app.

The candidate is a non-production build of this branch (scripts/build-app.sh with BUNDLE_ID_SUFFIX). It is
seeded with the #179 dev hooks (--incident-fixture, --incident-escalate-after, --marker-ready-after,
--hide-mascot, --app-reduce-motion), which the production bundle ID ignores. Beta 8 is Stream A's
instrumented build (research/179-cpu-baseline @948b80f, cpu-baseline.py), driven by CPU179_CASE.

Every launch uses --fixtures, --reset-settings and its own throwaway --defaults-suite, listed in
run.json. Nothing else in ~/Library is written.

Usage: scripts/incident-marker-cpu.py OUT --candidate APP [--beta8 APP] [--rounds 3] [--window 60]
"""
import argparse
import ctypes
import json
import os
from pathlib import Path
import platform
import plistlib
import select
import statistics
import subprocess
import time
import uuid

CASES = ("none", "minor", "major", "critical", "critical-static", "critical-hidden", "burst")
PRODUCTION = "dev.github-pet.GitHubPet"


def counters(directory):
    source = directory / "counter.c"
    source.write_text("""
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdint.h>
int counters(int pid, uint64_t *values) {
    struct rusage_info_v4 info;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info)) return -1;
    values[0] = info.ri_instructions;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS) return -1;
    values[1] = (uint64_t)((info.ri_user_time + info.ri_system_time) * (double)timebase.numer / timebase.denom);
    values[2] = info.ri_interrupt_wkups;
    values[3] = info.ri_pkg_idle_wkups;
    return 0;
}
""")
    library = directory / "counter.dylib"
    subprocess.run(["cc", "-dynamiclib", "-o", library, source], check=True)
    read = ctypes.CDLL(str(library), use_errno=True).counters
    read.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64)]

    def sample(pid):
        values = (ctypes.c_uint64 * 4)()
        stamp = time.monotonic()
        if read(pid, values) or not values[0]:
            raise RuntimeError(f"Retired instructions unavailable for PID {pid}")
        return stamp, values[0], values[1] / 1e9, values[2], values[3]

    return sample


def windowserver_cpu():
    """WindowServer's total CPU time in seconds (ps cputime, [[dd-]hh:]mm:ss.ss)."""
    pid = subprocess.check_output(["pgrep", "-x", "WindowServer"], text=True).split()[0]
    text = subprocess.check_output(["ps", "-o", "cputime=", "-p", pid], text=True).strip()
    days, _, rest = text.rpartition("-")
    parts = [float(p) for p in rest.split(":")]
    seconds = 0.0
    for p in parts:
        seconds = seconds * 60 + p
    return seconds + (int(days) * 86400 if days else 0)


def bundle_id(app):
    with (app / "Contents/Info.plist").open("rb") as file:
        return plistlib.load(file)["CFBundleIdentifier"]


def launch(build, app, case, suite, warmup):
    """Returns (process, expected-ready predicate) for one case."""
    binary = app / "Contents/MacOS/GitHubPet"
    env = {k: v for k, v in os.environ.items() if not k.startswith("GITHUB_PET_") and k != "CPU179_CASE"}
    args = [str(binary), "--defaults-suite", suite, "--reset-settings", "--fixtures"]
    if build == "candidate":
        tier = {"none": "none", "minor": "minor", "major": "major", "burst": "major"}.get(case, "critical")
        args += ["--incident-fixture", tier, "--marker-ready-after", str(warmup)]
        if case == "critical-hidden":
            args.append("--hide-mascot")
        if case == "critical-static":
            args.append("--app-reduce-motion")
        if case == "burst":
            args += ["--incident-escalate-after", str(warmup)]
        want_tier = "critical" if case == "burst" else tier
        eligibility = {"none": "notShown", "critical-hidden": "hidden", "critical-static": "still"}.get(case, "animate")

        def ready(line):
            return (line.startswith("GITHUBPET_MARKER_READY ")
                    and f"tier={want_tier} " in line and f"eligibility={eligibility} " in line
                    and f"burst={'true' if case == 'burst' else 'false'} " in line)
        marker = "GITHUBPET_MARKER_READY"
    else:
        env["CPU179_CASE"] = {"critical-hidden": "hidden"}.get(case, case)

        def ready(line):
            return line.startswith("CPU179_READY ")
        marker = "CPU179_READY"
    process = subprocess.Popen(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
    return process, ready, marker


def measure(build, app, sample, case, suite, window, warmup):
    process, ready, marker = launch(build, app, case, suite, warmup)
    try:
        deadline = time.monotonic() + warmup + 20
        buffer = b""
        line = None
        while time.monotonic() < deadline and line is None:
            if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
                break
            chunk = os.read(process.stdout.fileno(), 4096)
            if not chunk:
                break
            buffer += chunk
            for text in buffer.decode(errors="replace").splitlines():
                if text.startswith(marker) and buffer.endswith(b"\n"):
                    line = text
        if line is None or not ready(line):
            raise RuntimeError(f"{build} {case}: unexpected ready line {line!r} ({buffer[-400:]!r})")
        ws0, start = windowserver_cpu(), sample(process.pid)
        time.sleep(5.9 if case == "burst" else window)
        end, ws1 = sample(process.pid), windowserver_cpu()
        seconds = end[0] - start[0]
        return {
            "build": build, "case": case, "suite": suite, "ready": line, "seconds": round(seconds, 3),
            "app_M_instr_s": (end[1] - start[1]) / seconds / 1e6,
            "app_cpu_ms_s": (end[2] - start[2]) / seconds * 1000,
            "app_interrupt_wakeups_s": (end[3] - start[3]) / seconds,
            "windowserver_cpu_ms_s": (ws1 - ws0) / seconds * 1000,
            "load1": os.getloadavg()[0],
        }
    finally:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("output", type=Path)
    parser.add_argument("--candidate", type=Path, required=True, help="GitHubPet.app built from this branch")
    parser.add_argument("--beta8", type=Path, help="Stream A's instrumented Beta 8 GitHubPet.app")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--window", type=float, default=60)
    parser.add_argument("--warmup", type=float, default=25)
    parser.add_argument("--cases", nargs="+", choices=CASES, default=list(CASES))
    args = parser.parse_args()
    builds = {"candidate": args.candidate.resolve()}
    if args.beta8:
        builds["beta8"] = args.beta8.resolve()
    for name, app in builds.items():
        if bundle_id(app) == PRODUCTION:
            parser.error(f"{name}: never measure the production bundle ID")
    output = args.output.resolve()
    output.mkdir(parents=True)
    run = uuid.uuid4().hex[:10]
    sample = counters(output)
    rows, suites = [], []
    for round_number in range(1, args.rounds + 1):
        order = args.cases if round_number % 2 else list(reversed(args.cases))
        for case in order:
            names = list(builds) if round_number % 2 else list(reversed(builds))
            for build in names:
                if build == "beta8" and case == "critical-static":
                    continue  # Beta 8's critical marker is the static frame already ("critical")
                suite = f"dev.github-pet.cpu179.{run}.{build}.r{round_number}.{case}"
                suites.append(suite)
                row = measure(build, builds[build], sample, case, suite, args.window, args.warmup)
                row["round"] = round_number
                rows.append(row)
                print(json.dumps(row), flush=True)
                with (output / "samples.jsonl").open("a") as file:
                    file.write(json.dumps(row) + "\n")
    summary = {}
    for build in builds:
        for case in args.cases:
            values = [r for r in rows if r["build"] == build and r["case"] == case]
            if values:
                summary[f"{build}/{case}"] = {
                    k: statistics.median(r[k] for r in values)
                    for k in ("app_M_instr_s", "app_cpu_ms_s", "app_interrupt_wakeups_s", "windowserver_cpu_ms_s")
                }
    metadata = {"run": run, "builds": {k: {"path": str(v), "bundle": bundle_id(v)} for k, v in builds.items()},
                "architecture": platform.machine(), "macOS": platform.mac_ver()[0],
                "model": subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
                "defaultsSuites": suites, "rounds": args.rounds, "window": args.window, "warmup": args.warmup,
                "medians": summary}
    (output / "run.json").write_text(json.dumps(metadata, indent=2) + "\n")
    for key, value in summary.items():
        print(f"{key}: " + ", ".join(f"{k} {v:.3f}" for k, v in value.items()))


if __name__ == "__main__":
    main()
