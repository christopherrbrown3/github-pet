# #179 Beta 8 incident CPU baseline

Source revision `8ef95809affbcb626f2a88646b3b7a9b2ccb2545`. Native arm64 SwiftPM release build on an Apple M2 MacBook Air (Mac14,2), macOS 27.0. The app was started directly from its signed bundle with `--fixtures --defaults-suite <unique-suite> --reset-settings`. The updater had an empty public-key fixture and a loopback feed.

## Method

The runner uses the app process's `proc_pid_rusage` retired-instruction delta divided by monotonic wall time. It also records user plus system CPU time and the host's one-minute load. This follows the [#174 comparison](https://github.com/christopherrbrown3/github-pet/pull/174), using 25 s of warm-up, 60 s steady-state windows and three rounds whose order reverses in round two. The burst uses one approximately 6 s window per launch. The FPS probes use 15 s windows after the same warm-up.

The temporary hooks seed the offline status simulator before the first poll and read back the tier, visibility, marker phase, pack availability and effective Reduce Motion after warm-up. For the burst, the script injects a new critical incident over an existing major incident using the native fixture action. This exercises the marker burst on an already helmeted mascot. The hidden case retains a critical incident with the pet disabled from launch.

For the continuous probe, the native mascot timeline uses the requested interval and renders Beta 8's critical marker with the first four seconds of its burst phase repeated, omitting the settle. The requested intervals are scheduler inputs. The runner measures process-level work, including mascot redraws and ordinary application work. Delivered frames, compositor/GPU work and energy are outside the measurement. The probe estimates the cost of continuously drawing Beta 8's animated marker geometry. A new design or renderer needs its own measurement.

## Results

| Case | Round 1 | Round 2 | Round 3 | Median M instr/s | Median CPU % |
| --- | ---: | ---: | ---: | ---: | ---: |
| No incident | 5.85 | 5.66 | 5.89 | 5.85 | 0.49 |
| Minor, static | 9.13 | 8.80 | 8.71 | 8.80 | 0.46 |
| Major, static | 8.63 | 8.69 | 8.63 | 8.63 | 0.80 |
| Critical, static | 8.49 | 8.68 | 8.59 | 8.59 | 0.72 |
| Critical, pet hidden | 2.96 | 3.07 | 2.97 | 2.97 | 0.09 |
| Major → critical burst | 120.08 | 120.38 | 122.51 | 120.38 | 5.42 |
| Critical, 8 FPS | 46.71 | 46.93 | 47.55 | 46.93 | 1.40 |
| Critical, 12 FPS | 58.40 | 57.65 | 58.43 | 58.40 | 4.55 |
| Critical, 15 FPS | 66.14 | 65.75 | 66.27 | 66.14 | 1.70 |
| Critical, 30 FPS | 111.18 | 111.88 | 112.55 | 111.88 | 2.95 |

Round columns are in millions of retired instructions per second. One-minute host load at launch ranged from 2.08 to 12.84. CPU percentage is relative to one logical CPU.

The **critical steady-state budget is 10.74 M instr/s** (Beta 8 critical median × 1.25). The corresponding limits are 11.00 M instr/s for minor and 10.79 M instr/s for major. Use the matched tier and fixture setup when comparing an implementation. Measure burst and hidden behavior separately.

At the tested intervals, continuous critical rendering used 4.37×, 5.44×, 6.16× and 10.42× the critical budget at 8, 12, 15 and 30 FPS respectively.

## Isolation and provenance

- The bundle domain was `dev.github-pet.GitHubPet.cpu179-00d8c9615c`.
- The smoke suites were `dev.github-pet.cpu179.00d8c9615c.r1.{critical,burst,fps8,hidden}`.
- The measurement suites were `dev.github-pet.cpu179.29a5401a13.r{1,2,3}.{none,minor,major,critical,hidden,burst,fps8,fps12,fps15,fps30}`.
- Build 574, native arm64. Executable SHA-256 `b11dea4d9820198cc4220ef9b2db587e824eab5ec0161d3b07aa90631dcee446`.
- Ad-hoc signature verified with `codesign --verify --deep --strict`. Source diff against the pinned revision was empty after the build.
- Raw results are in `/tmp/cpu179-measured/samples.csv` (SHA-256 `f00058ead94dd15e13bc5f6074512d3ed41e237e95f37a0a77da1a004f86785d`). The launch log is `/tmp/cpu179-measured.log`.

## Reproduce

Run from this research branch with a dedicated clean worktree pinned to the source revision.

```sh
python3 docs/design/incidents/179/cpu-baseline.py /tmp/cpu179-run --checkout /path/to/beta8-worktree
```

The script restores its temporary Swift changes after building. It records each launch's suite, elapsed time, raw instructions, CPU seconds and load in `samples.csv`, with build and host metadata in `run.plist`. Use `--app` to repeat measurements with the same instrumented bundle.
