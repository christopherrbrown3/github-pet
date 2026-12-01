#!/usr/bin/env python3
"""Build and measure the native Beta 8 fixture app on macOS."""
import argparse
import csv
import ctypes
import os
from pathlib import Path
import platform
import plistlib
import select
import statistics
import subprocess
import time
import uuid

BASE = "8ef95809affbcb626f2a88646b3b7a9b2ccb2545"
CASES = ("none", "minor", "major", "critical", "hidden", "burst",
         "fps8", "fps12", "fps15", "fps30")
ROOT = Path(__file__).resolve().parents[4]


def replace(path, anchor, replacement):
    original = path.read_text()
    if original.count(anchor) != 1:
        raise RuntimeError(f"Expected one instrumentation anchor in {path}")
    path.write_text(original.replace(anchor, replacement))


def instrument(root):
    model = root / "Sources/GitHubPet/AppModel.swift"
    view = root / "Sources/GitHubPet/MascotView.swift"
    replace(model, "ServiceStatusSimulator()", """{
        let scenario = ProcessInfo.processInfo.environment["CPU179_CASE"]
        guard let scenario else { return ServiceStatusSimulator() }
        let simulator = ServiceStatusSimulator(incidents: [])
        if scenario != "none" {
            let impact: IncidentImpact = switch scenario {
            case "minor": .minor
            case "major", "burst": .major
            default: .critical
            }
            simulator.injectIncident(impact: impact)
        }
        return simulator
    }()""")
    replace(model, "        settings = loaded", """        if ProcessInfo.processInfo.environment["CPU179_CASE"] == "hidden" {
            loaded.mascotVisible = false
        }
        settings = loaded""")
    replace(model, "        sync(now: clock())\n        refresh()", """        sync(now: clock())
        refresh()
        if let scenario = ProcessInfo.processInfo.environment["CPU179_CASE"] {
            Task { @MainActor [weak self] in
                try await Task.sleep(for: .seconds(25))
                guard let self else { return }
                if scenario == "burst" { self.injectServiceIncident(.critical) }
                let phase = self.markerPhase(at: self.clock(), reduced: self.effectiveReducedMotion)
                let tier = self.incidentMarker.map { String(describing: $0.tier) } ?? "none"
                print("CPU179_READY \\(tier) \\(self.settings.mascotVisible) \\(phase.time != nil) \\(self.pack != nil) \\(self.effectiveReducedMotion)")
                fflush(nil)
            }
        }""")
    replace(view, "    private var redraw: Redraw {", """    private static let probeFPS = ProcessInfo.processInfo.environment["CPU179_CASE"]
        .flatMap { $0.hasPrefix("fps") ? Double($0.dropFirst(3)) : nil }

    private var redraw: Redraw {
        if let fps = Self.probeFPS, model.incidentMarker != nil { return .continuous(fps: fps) }""")
    replace(view, "phase: model.markerPhase(at: date, reduced: reduced)", """phase: Self.probeFPS != nil && !reduced
                                       ? marker.phase(now: date, burst: .init(start: date.addingTimeInterval(
                                           -date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4)),
                                           fromTier: marker.tier), reducedMotion: false, alertsAllowed: true)
                                       : model.markerPhase(at: date, reduced: reduced)""")


def build(root, directory, suffix):
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
    if head != BASE:
        raise RuntimeError(f"Build must run from {BASE}")
    paths = [root / f"Sources/GitHubPet/{name}.swift" for name in ("AppModel", "MascotView")]
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", *paths], cwd=root, check=True)
    originals = {path: path.read_bytes() for path in paths}
    key = directory / "empty-public-key.txt"
    key.touch()
    env = dict(os.environ, BUNDLE_ID_SUFFIX=suffix, SPARKLE_PUBLIC_KEY_FILE=str(key),
               SPARKLE_FEED_URL="http://127.0.0.1:9/appcast.xml", RELEASE_VERSION="0.1.0-beta.8",
               CLANG_MODULE_CACHE_PATH=str(directory / "module-cache"))
    try:
        instrument(root)
        subprocess.run(["scripts/build-app.sh", "release"], cwd=root, env=env, check=True)
    finally:
        for path, original in originals.items():
            path.write_bytes(original)
    return root / ".build/app/GitHubPet.app"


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
    values[1] = (uint64_t)((info.ri_user_time + info.ri_system_time)
                           * (double)timebase.numer / timebase.denom);
    return 0;
}
""")
    library = directory / "counter.dylib"
    subprocess.run(["cc", "-dynamiclib", "-o", library, source], check=True)
    read = ctypes.CDLL(str(library), use_errno=True).counters
    read.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64)]

    def sample(pid):
        values = (ctypes.c_uint64 * 2)()
        stamp = time.monotonic()
        if read(pid, values) or not values[0]:
            raise RuntimeError(f"Retired instructions unavailable for PID {pid}")
        return stamp, *values

    return sample


def measure(binary, sample, suite, case, window):
    env = {key: value for key, value in os.environ.items() if not key.startswith("GITHUB_PET_")}
    env["CPU179_CASE"] = case
    with subprocess.Popen([binary, "--defaults-suite", suite, "--reset-settings", "--fixtures"],
                          env=env, stdout=subprocess.PIPE, bufsize=0) as process:
        try:
            deadline = time.monotonic() + 40
            buffer = b""
            while time.monotonic() < deadline:
                if not select.select([process.stdout], [], [], deadline - time.monotonic())[0]:
                    break
                chunk = os.read(process.stdout.fileno(), 4096)
                if not chunk:
                    break
                buffer += chunk
                if b"CPU179_READY " in buffer and buffer.endswith(b"\n"):
                    break
            start = sample(process.pid)
            tier = case if case in ("none", "minor", "major") else "critical"
            expected = f"CPU179_READY {tier} {str(case != 'hidden').lower()} {str(case == 'burst').lower()} true false"
            if expected.encode() not in buffer.splitlines():
                raise RuntimeError(f"Expected {expected!r}, got {buffer!r}")
            time.sleep(5.98 if case == "burst" else window)
            end = sample(process.pid)
            seconds = end[0] - start[0]
            return seconds, end[1] - start[1], (end[2] - start[2]) / 1e9
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New directory for measurements and metadata")
    parser.add_argument("--checkout", type=Path, default=ROOT,
                        help="Dedicated, clean worktree checked out at the Beta 8 source revision")
    parser.add_argument("--app", type=Path, help="Reuse an instrumented build from this script")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--window", type=float, default=60)
    parser.add_argument("--cases", nargs="+", choices=CASES, default=CASES)
    parser.add_argument("--probe-window", type=float, default=15,
                        help="Seconds per continuous-marker probe")
    args = parser.parse_args()
    if args.rounds < 1 or min(args.window, args.probe_window) <= 0:
        parser.error("rounds and windows must be positive")
    output = args.output.resolve()
    output.mkdir()
    run = uuid.uuid4().hex[:10]
    app = args.app.resolve() if args.app else build(args.checkout.resolve(), output, f".cpu179-{run}")
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    bundle = info["CFBundleIdentifier"]
    if not bundle.startswith("dev.github-pet.GitHubPet.cpu179-") or info["GitHubPetSourceRevision"] != BASE:
        raise RuntimeError("Expected a suffixed Beta 8 probe bundle")
    metadata = {
        "bundle": bundle,
        "source": BASE,
        "architecture": platform.machine(),
        "macOS": platform.mac_ver()[0],
        "model": subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
        "app": str(app),
    }
    with (output / "run.plist").open("wb") as file:
        plistlib.dump(metadata, file)
    print(f"Bundle defaults domain {bundle}", flush=True)
    sample = counters(output)
    with (output / "samples.csv").open("w", newline="") as file:
        writer = csv.writer(file)
        writer.writerow(["round", "case", "suite", "seconds", "instructions", "cpu_seconds", "load"])
        rows = {case: [] for case in args.cases}
        for round_number in range(1, args.rounds + 1):
            order = args.cases if round_number % 2 else reversed(args.cases)
            for case in order:
                suite = f"dev.github-pet.cpu179.{run}.r{round_number}.{case}"
                print(f"Suite {suite}", flush=True)
                load = os.getloadavg()[0]
                window = args.probe_window if case.startswith("fps") else args.window
                seconds, instructions, cpu = measure(app / "Contents/MacOS/GitHubPet", sample, suite, case, window)
                writer.writerow([round_number, case, suite, seconds, instructions, cpu, load])
                file.flush()
                rows[case].append(instructions / seconds / 1e6)
                print(f"{case}: {rows[case][-1]:.3f} M instr/s", flush=True)
        for case, values in rows.items():
            print(f"{case} median: {statistics.median(values):.3f} M instr/s")


if __name__ == "__main__":
    main()
