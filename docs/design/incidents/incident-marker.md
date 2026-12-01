# GitHub incident marker (#37, #179)

A separate marker for a confirmed, unresolved GitHub service incident (#11). It is funny but hard to miss: a siren for every incident, flames for major ones, and flames plus billowing smoke for critical ones. Since #179 it keeps moving, calmly, for as long as the incident lasts. The marker never changes the count badge, which still counts actionable items only.

The machine-readable spec is [`incident-marker.json`](incident-marker.json). developer-2 transcribes it into Swift constants, and a unit test reads the json so the two cannot drift. Keep key names stable and values as plain numbers. The siren glyph is [`assets/mascots/mona-pet-v1/ui/incident-siren.svg`](../../../assets/mascots/mona-pet-v1/ui/incident-siren.svg). It uses the same coordinates as the json, with the light palette.

## Route

The marker is procedural (route B): flames, smoke and the beacon sweep are drawn natively from parameters, so they animate at any size, switch palette in dark mode and need no new raster pipeline. The siren is the one hand-authored vector piece. We need no image-generation artwork. If the flat vector fire looks wrong next to the painted mascot in live review, painterly art can be reconsidered then.

## When it shows

| Incident state | Marker |
|---|---|
| Fresh, unresolved, impact `none` or `minor` | minor |
| Fresh, unresolved, impact `major` | major |
| Fresh, unresolved, impact `critical` | critical |
| No unresolved incident; component-only `degraded_performance`; maintenance; resolved | none |
| Stale status, failed fetch, loading | none; these keep their own unknown/stale indicators |

## Tiers

- **minor:** the siren, its glow and a rotating beacon sweep.
- **major:** the minor layers plus six flame tongues (three at 64 pt) along the ground behind the mascot. At every size the tallest tips stay at or below canvas y 142.
- **critical:** taller flames (tips at or below y 88 at every size) plus smoke rising from both flanks (top edge at or below y 70).

## Geometry

Units are the 256-unit art canvas, with the origin at the top-left of the S×S art square and y pointing down. One unit is S/256 points.

The marker is drawn in world space and anchored to the ground. It does not rotate with the #29 sway. It uses the existing panel and does not grow it or move the ground anchor.

Measured from the mona-pet-v1 frames, the mascot occupies x 51–211 and y 20–231 in every pose. The marker lives in the free space:

- **Siren:** bottom-left, x 10–46 and y 202–248. That is diagonally opposite the count badge.
- **Flames:** along `baseY` 246, visible on both flanks and between the tentacles.
- **Smoke:** rises from both flanks, x roughly 0–60 and 196–256.

Layer order, back to front:

1. beacon sweep
2. smoke
3. flames
4. siren
5. mascot art
6. DEMO and count labels

### Keep-out

No marker pixel may appear:

- above canvas y 64, the label lane plus the top quarter of the art square;
- within 2 pt of the DEMO rect;
- within 2 pt of the full reserved `99+` count slot.

The count text also carries the data-quality signal (`2+`, `?`), so this protects it too. The native renderer also clips every layer below the live label zone. Even so, the shapes are designed so that the clip never shows.

`render-incident-preview.swift` draws every tier unclipped at 64, 128 and 256 and finds the topmost marker row over 397 frames:

- the static frame;
- a new incident's burst and settle, plus one ambient loop after it, at 30 fps;
- the ambient loop on its own, at 60 samples a second.

| Tier | Topmost row | Keep-out |
|---|---|---|
| minor | y 94 | PASS |
| major | y 94 | PASS |
| critical | y 70 | PASS |

Before any `99+` badge or DEMO label is drawn, there are at least 6 units of clearance. Hover keeps measuring its #27 gap to the mascot art only. When the hover popover flips left at the right screen edge it may cover the siren; PM accepted this.

### Small sizes

At 64 pt:

- **Flames** simplify to three wider tongues, with only the outer and core layers.
- **Smoke** puffs keep a radius of at least 12 units (3 pt), with three per emitter.
- **Siren** stays at about 10 pt.
- **Side gutters:** the 16 pt panel gutters are available but not used by default.

## Motion

#179 adds an ambient loop, so the marker keeps moving for the whole incident instead of freezing after its burst. Exactly one of these modes applies at a time:

| Mode | When | Rate |
|---|---|---|
| Burst | about 6 s after a new incident or a tier rise | 30 fps |
| Ambient | every other moment while the marker shows, motion is allowed and the pet can be seen | 10 fps |
| Static frame | Reduce Motion (system or app), quiet hours or snooze | no ticks |
| Not drawn | the panel is hidden or fully occluded, the screens sleep, or the user session is inactive | no ticks |

Stale or failed status still hides the marker, as before.

### Burst

- **Length:** about 6 s at 30 fps:
  - 300 ms opacity fade-in from 0, eased with `cubic-bezier(0.2,0.8,0.2,1)`. Flame heights are not scaled. For a new incident every layer fades in, including the siren. On a tier rise only the newly added layers fade in, and layers already shown stay fully opaque, so the siren never blinks out;
  - full motion;
  - over the last 600 ms the burst eases into the ambient loop (see [Joining](#joining)). It no longer crossfades to the static frame.
- **What starts a burst:**
  - first confirmation of a new unresolved incident;
  - any upward tier change of a known open incident: minor→major, minor→critical or major→critical. It plays once per tier reached for that incident id.
- **What stays silent (no burst):**
  - tier drops;
  - reaching a tier again that the incident already reached (critical→major→critical);
  - reopens;
  - baseline at first sync or after an account/scope change;
  - a noncomparable reconnect;
  - an unchanged poll.

  Silent events now land in the ambient loop instead of the static frame. A marker that is already active at baseline appears in ambient motion, with no fade-in and no burst.
- **Flames:** shape only. Colors and alpha stay constant. #179 retimed the burst flicker from 0.42 s and 0.61 s waves with a 0.9 s lean to **0.6 s and 0.8 s waves with a 1.2 s lean**, which are the ambient periods. The amplitudes are unchanged. At the old periods, the flame tips at 256 pt in light mode flashed 4 times a second under the measure in [Accessibility](#accessibility).
- **Smoke:** puffs live for 2.4 s and are staggered 600 ms apart. They drift up and outward, grow from 10 to 24 units and fade linearly. Each puff is a three-lobe soft cluster. New in #179: each puff's alpha rises from 0 over its first 15% of life, so puffs no longer pop in.
- **Beacon:** one clockwise sweep every 1.2 s. It is a 36° wedge with radius 120 and feathered edges. The radius means it never reaches the keep-out band.
- **Siren:** new in #179, it pulses with the sweep, as in ambient: one pulse per 1.2 s turn.
- **Other gestures:** the burst does not trigger the #29 mascot gesture and runs independently of it.

### Ambient loop

Every ambient period divides 2.4 s, so the loop repeats exactly every 2.4 s: 24 frames at 10 fps. The values are in [`incident-marker.json`](incident-marker.json) under `ambient`.

| Layer | Tiers | Ambient | Burst, for comparison |
|---|---|---|---|
| Beacon sweep | all | one clockwise turn every 2.4 s, alpha 0.38 | every 1.2 s, alpha 0.42 |
| Siren glow | all | alpha 0.42–0.72 and radius 30–38 units, one pulse per sweep turn, peaking as the sweep points straight up (0.42 Hz) | the same pulse at the burst's sweep rate (0.83 Hz) |
| Siren lamp | all | a soft white highlight inside the dome (centre 28, 212; radius 13), alpha 0–0.3 with the same pulse | the same |
| Flames | major, critical | height 0.80–1.00 of each tongue (0.6 s and 0.8 s waves); lean ±7 units over 1.2 s (±10 at 64 pt); the mid and core flames lag the outer one by 0.12 and 0.24 of a cycle, so the inside of the fire moves too | height 0.86–1.00, lean ±6, no lag |
| Smoke | critical | the same puff stream as the burst, never stopping: 4 puffs per emitter (3 at 64 pt), each living 2.4 s, 600 ms apart, with the alpha-in ramp | the same |

**Why these values:**

- **Visible at 64 pt.** Flame height swings by 20% of the tongue, so the tall 64 pt flanks move about 5 pt. The lean is about 2.5 pt. The sweep crosses the whole left side every 2.4 s.
- **Calm.** Flames change shape, never colour or alpha. The siren pulses below 1 Hz. Every layer passes the flash measure in [Accessibility](#accessibility).
- **Safe.** The peak flame height is the same as the burst's (factor 1.0), so `flames.maxTip` holds. The other layers never go beyond the burst's footprint, except the siren glow, whose radius grows to 38 (top y 176, far below the band).
- **Fits the helmet loop.** The helmet blinks every 2.375 s and the ambient loop repeats every 2.4 s. Neither has a strong beat, so they need no sync.

### Joining

- **Burst → ambient:** over the burst's last 600 ms every parameter is interpolated from its burst value to its ambient value. That covers flame height and lean per tongue and nested layer, the nested lag, beacon alpha and smoke alpha-in. There is no image crossfade and no snap.
  - The beacon's angle is the integral of its speed, and the speed eases linearly from 300°/s to 150°/s, so the angle never jumps.
  - After a burst, the ambient angle is `45° + 150°/s × t`, with t counted from the burst start.
- **Static → ambient:** when Reduce Motion turns off, quiet hours end, or the marker is first shown at baseline, the static frame eases into ambient over 600 ms by the same interpolation. There is no fade-in and no burst.
- **Ambient → static:** when Reduce Motion or quiet hours start, the static frame is drawn immediately with no crossfade, just as a burst is cancelled today. The marker stays visible.
- **Hidden → shown:** nothing is drawn and nothing ticks while the panel is hidden, occluded, asleep or switched out. On reveal, ambient resumes at the current clock with no replay and no fade-in.
- **Tier changes without a burst:** a tier drop removes layers at once, as today. A silent tier rise, such as reaching critical again, adds the new layers at once, already in ambient motion.

The ambient clock starts at the burst start when the incident has had a burst while shown. Otherwise it starts when ambient began. Any origin is fine, as long as motion stays continuous while it can be seen.

## Static frame

The static frame is used only under Reduce Motion, quiet hours and snooze. It is no longer used after a burst or at baseline:

- the siren lit with its glow (no pulse);
- the beacon frozen at −100°, pointing up the left margin, away from the count, at alpha 0.34;
- the tier's flames at 0.93 of their height with no lean;
- critical smoke as four still puffs at 0.8 alpha.

It has the same footprint as the animated marker, so there is no layout shift.

## Color and contrast

The palette has light and dark tokens. Every drawn alpha is the token alpha × the layer's alpha scale × the burst envelope. The siren lamp reuses the gloss token, so #179 adds no colour.

The panel floats over any wallpaper, so:

- the outer flame always carries a 1 pt darker rim;
- the siren carries a near-black outline at least 1 pt wide;
- smoke is a darker grey in light mode and a lighter grey in dark mode.

The orange flames and red glow also outline the black mascot. That improves its known low contrast in dark mode while an incident is shown.

## Accessibility

- **Hover:** the top line reads `GitHub incident: <name>`.
- **VoiceOver and menu-bar label:** `N items, 1 active GitHub incident`.
- **Privacy:** privacy settings apply as elsewhere.
- **Reduce Motion** (system or app), quiet hours and snooze draw the static frame, as before.
- **Flashing (WCAG 2.3.1):** at most 3 flashes in any 1 s.
  - A flash is a pair of opposing changes in relative luminance of at least 0.1, where the darker state is below 0.80.
  - The measure is the mean luminance of every 8 × 8 pt square of the marker over the panel background, on a 4 pt grid. It covers the burst at 30 fps followed by ambient at 10 fps, and the ambient loop on its own. The mascot is left out, which is the worst case.
  - Single pixels are not the measure. A moving 1 pt rim turns a pixel twice each time it passes, and WCAG's own threshold is an area larger than the whole marker. The preview tool still reports single-pixel counts for information.

| Size | Worst 8 pt square, burst then ambient | Worst 8 pt square, ambient only | Single pixel (information) |
|---|---|---|---|
| 64 | 2/s | 2/s | 4/s |
| 128 | 3/s (light, critical) | 2/s | 4/s |
| 256 | 3/s (light, critical) | 3/s (light, critical) | 5/s |

There is no margin at 128 and 256 pt in light mode for the critical tier. If the native renderer measures 4/s there, change the design rather than the measure: first try a smaller flame `heightAmp` for critical, then lighter smoke.

## CPU plan

### Why Beta 8's drawing path can't carry the ambient loop

In Beta 8 the marker is a SwiftUI `Canvas` inside `MascotView`'s `TimelineView`. Every marker frame re-evaluates the whole mascot scene (art, labels, effects) and makes the hosting view update. #174 measured that a redraw is mostly AppKit and SwiftUI host work, not our drawing.

During an incident, Beta 8 redraws about 1.7 times a second, for the helmet loop's frame changes. Ambient at 10 fps on the same path would be about 6 times as many redraws. That is several times over the +25% budget, at any frame rate in the 8–15 fps range the issue allows.

**Requirement:** ambient frames must not re-evaluate or invalidate the SwiftUI mascot scene. `MascotView.redraw` keeps its current choice: `markerBursting` stays true only during a burst, and the helmet loop keeps its own idle schedule.

### Route A (recommended): animations run by Core Animation

- **Own view.** Move the marker into its own layer-backed `NSView`, behind the hosting view in the same panel, clipped to `IncidentMarker.frame(in:)`. Put the whole marker, burst included, in one layer tree, so there are never two renderers to keep in step.
- **Layers:**
  - **Beacon:** one pre-rendered feathered wedge image, turned by a repeating `transform.rotation` animation.
  - **Siren:** the body is a static image. The glow layer pulses with opacity and scale keyframes, and the lamp layer pulses in opacity. Both are phase-locked to the beacon through `beginTime`.
  - **Flames:** one `CAShapeLayer` per nested scale, with the rim as the outer layer's stroke. Each layer has a repeating `path` keyframe animation of 24 paths, one per 100 ms over 2.4 s. Every path has the same structure, so Core Animation can interpolate between them.
  - **Smoke:** one layer per puff, all sharing one pre-rendered three-lobe image, with position, scale and opacity keyframes offset by the stagger.
- **Frame rate.** Set `preferredFrameRateRange` on every animation (macOS 12 and later; the app targets 13): 8–10 fps, preferring 10, for ambient, and 30 fps for the burst.
- **App work.** Between state changes the app does no work per frame: the window server plays the animations. The app rebuilds them only when the tier, size, appearance, suppression or visibility changes.
- **Cost moves.** Because the window server does the frame work, measure its CPU too (see below).

### Route B (fallback): only the marker redraws, at 10 fps

- The marker gets its own view and layer, as in route A. A 10 fps timer with leeway draws into that layer only and never touches SwiftUI.
- Cache whatever doesn't move as images: the siren body, the wedge and the puff. Each frame then only composites them with transforms and fills three flame paths.
- If route B misses the budget, try route A before lowering the frame rate.

### No drawing while the pet can't be seen (both routes)

Stop the ambient animations or timer when any of these happens:

- the panel is ordered out or the mascot is hidden;
- `NSWindow.didChangeOcclusionStateNotification` reports an `occlusionState` without `.visible`;
- `NSWorkspace.screensDidSleepNotification` or `willSleepNotification` fires;
- `NSWorkspace.sessionDidResignActiveNotification` fires.

Restart on the opposite notification, at the phase the clock gives, with no replay and no fade-in. Developer tests cover this: no marker frames and no running animations while occluded or hidden.

### Budget and measurement

Use the #174 method:

- release builds with non-production bundle suffixes;
- `--fixtures`, an isolated `--defaults-suite` and `--reset-settings` for every run;
- each run has a 20 s warm-up and then a 90 s window;
- Beta 8 (`8ef9580`) and the head alternate, 3 rounds, reporting medians;
- retired instructions (`proc_pid_rusage`) are the main metric, and CPU % is secondary.

| Scenario | Pass |
|---|---|
| Demo incident (the minor tier from the fixtures), pet visible | ≤ +25% instructions/s over Beta 8 in the same scenario |
| Critical incident, pet visible: the heaviest ambient, with flames and smoke | ≤ +25% over Beta 8 at critical |
| Critical incident, panel fully occluded by another window | ≤ Beta 8 |
| Critical incident, Reduce Motion on | ≈ Beta 8 (static frame) |
| No incident | within noise of Beta 8 |

- **Critical setup.** Only the Debug menu can inject critical today, and the delegates may not use synthetic clicks. dev-179 should add a dev-only launch hook for it, ignored under the production bundle ID like the existing dev hooks. Then build Beta 8 with the same uncommitted scratch hook, as #174 did with `CPUPROBE_NO_INCIDENT`.
- **Window server.** For route A, also report the change in WindowServer CPU time (`ps -o cputime`) over the same windows. It's for information, and PM judges it.
- **Over budget.** Anything above +25% needs PM sign-off.

## Previews

The `previews/` folder holds design previews. They are not native MascotView renders and not live desktop captures, and DEMO and the count label are not drawn in them. `preview-report.txt` lists every file and check.

`render-incident-preview.swift` draws the json with CoreGraphics behind the real helmet loop, `incident-idle`, which is what the pet shows during an incident.

- **Sheets** (`incident-<size>-<appearance>.png`):
  - Mona at 64, 128 and 256 pt, light and dark, at 2×.
  - **Rows:** minor, major, critical.
  - **Columns:** static; burst at 0.05 s (mid fade-in of a new incident) and at 1.2 s; ambient at 0.6 s and 1.8 s.
  - `incident-128-light-keepout.png` also outlines the lane plus the y < 64 keep-out band in blue.
- **Ambient loops** (`ambient-<size>-<appearance>.gif`):
  - one 2.4 s loop at 10 fps, tiers left to right;
  - 64 and 128 pt at 2×, 256 pt at 1× to keep the repository light;
  - `ambient-128-<appearance>-little-chris.gif` shows the same loop behind Little Chris.
- **Join** (`join-128-light.gif`): a new minor, major and critical incident, side by side. The 6 s burst is shown at 15 fps to keep the file small (the checks use all 30 fps), then one ambient loop follows.

The panels are clipped like the native marker, to the panel's full width. At 64 pt the 96 pt panel's gutters show the edge of the sweep and the siren glow, as they already do in the app.

GIF frame timing is only approximate in some viewers, so live review with Reduce Motion off still judges motion quality.

Regenerate the previews and checks (about 5 minutes; add `checks` as a third argument to skip the images):

```sh
swift docs/design/incidents/render-incident-preview.swift "$PWD" docs/design/incidents/previews
```
