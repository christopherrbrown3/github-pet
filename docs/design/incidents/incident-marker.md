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

`render-incident-preview.swift` draws every tier unclipped at 64, 128 and 256 and finds the topmost marker row over 487 model frames and 246 interpolated frames:

- the static frame;
- a new incident's burst and settle, plus one ambient loop after it, at 30 fps;
- a static→ambient entry, plus one ambient loop after it, at 30 fps;
- the ambient loop on its own, at 60 samples a second;
- the instants halfway between Core Animation keyframes (burst, entry and ambient), drawn by linear interpolation of every keyframed value, including the rim stroke, glow radius and puff positions (see [Renderer timing](#renderer-timing)).

| Tier | Topmost row | Keep-out |
|---|---|---|
| minor | y 94 | PASS |
| major | y 94 | PASS |
| critical | y 70 | PASS |

Before any `99+` badge or DEMO label is drawn, there are at least 6 units of clearance. Hover keeps measuring its #27 gap to the mascot art only. When the hover popover flips left at the right screen edge it may cover the siren; PM accepted this.

### Small sizes

At 64 pt:

- **Flames** simplify to three wider tongues, with only the outer and core layers.
- **Smoke** puffs keep a radius of at least 12 units (3 pt). There are three per emitter, as at every size.
- **Siren** stays at about 10 pt.
- **Side gutters:** the 16 pt panel gutters are available but not used by default.

## Motion

#179 adds an ambient loop, so the marker keeps moving for the whole incident instead of freezing after its burst. Exactly one of these modes applies at a time:

| Mode | When | Rate |
|---|---|---|
| Not drawn | no fresh confirmed incident (stale, failed, loading, resolved) | nothing |
| Hidden | the marker shows but the pet can't be seen (see [Eligibility](#eligibility)) | no animations, no timers |
| Static frame | the pet can be seen, but motion is suppressed: Reduce Motion (system or app), quiet hours or snooze | no animations, no timers |
| Burst | about 6 s after a new incident or a tier rise, while eligible | 30 fps keyframes |
| Entry | 600 ms when suppression ends while the pet can be seen | 30 fps keyframes |
| Ambient | every other eligible moment | 10 fps keyframes |

### Eligibility

One predicate decides whether the marker may move. It gates **both** creating a burst and playing ambient. There is no separate burst check.

```
shown       = a fresh, confirmed, unresolved incident (IncidentMarker.current is non-nil)
visible     = panel ordered in and the mascot not hidden
              AND window.occlusionState contains .visible
              AND displays awake (no screensDidSleep without a later screensDidWake)
              AND system awake (no willSleep without a later didWake)
              AND user session active (NSWorkspace session, not NSApp.isActive and not the panel's key status)
suppressed  = effective Reduce Motion (system OR app) OR quiet hours OR snooze (feature-enabled snooze or legacy stored snooze)

(dev-179: the app uses the effective values, as for every other animation: a snooze or quiet hours hidden by the build (#95, #107) never suppresses, whatever is stored. Open for PM: whether a legacy stored snooze with the feature hidden should suppress the marker only.)

animate     = shown AND visible AND NOT suppressed
showStatic  = shown AND visible AND suppressed
```

The non-key `NSPanel` is never key, and the app is usually inactive. Neither of those affects `visible`.

**Recompute the whole predicate** from current state on every one of these. Read `occlusionState`, the session state and the settings again each time:

- the marker view's first attach to its window, and every move to a window;
- panel order in and out, and mascot hide and show;
- `NSWindow.didChangeOcclusionStateNotification`;
- `NSWorkspace.activeSpaceDidChangeNotification` and `NSApplication.didChangeScreenParametersNotification`;
- `screensDidSleep`/`screensDidWake`, `willSleep`/`didWake`, and `sessionDidResignActive`/`sessionDidBecomeActive` (NSWorkspace);
- `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` and the app's Reduce Motion setting;
- the quiet-hours start and end boundaries (a one-shot timer at the next boundary, not polling), and snooze start, end and expiry;
- every source change: poll result, freshness expiry into stale, failure, recovery, resolution, and tier change;
- size, skin and appearance changes, which rebuild the layers and then recompute.

An opposite notification alone never authorizes a restart. `didWake` does not mean visible. It only triggers a recompute, and the recompute may still find the panel occluded or the session inactive.

**Transitions:**

| From → to | What happens |
|---|---|
| any → not shown | Remove the marker layers. Cancel any burst. |
| animate → hidden | Cancel the burst. It is consumed and never replayed. Remove every marker animation and timer. In a disabled-actions `CATransaction`, set the layers' model values to the static frame, so that anything composited before the next recompute is a meaningful still. |
| hidden → animate (reveal) | Re-evaluate the source first. If it expired to stale while hidden, the marker is not shown. Otherwise add ambient animations at the current model time `u`. There is no burst, no replay, no fade-in and no entry. |
| animate → static (suppression) | In a disabled-actions `CATransaction`, set every layer's model values to the shared model's static frame, then remove every animation. The still is those explicit model values. A frozen presentation state is not the still. A burst in progress is cancelled and consumed. |
| static → animate (suppression ends) | Play the 600 ms [entry](#joining), then ambient. |
| hidden ↔ static | Nothing animates either way. On reveal into static, set the static model values. |

**Events while not animating.** A new incident or tier rise that arrives while `animate` is false is recorded as seen for its id and tier. It never bursts later. When motion becomes allowed, the marker enters ambient (by the entry after suppression, or directly on reveal).

### Clock

There is one model time `u`, in seconds, per marker. Every frame of every mode is the shared model evaluated at `u` (the `params` function in `render-incident-preview.swift`).

- **Epoch.** `u` counts from the marker's epoch, read from one monotonic host clock (`CACurrentMediaTime`). The epoch, bursts and entries are on this clock, so a wall-clock correction never replays, skips or re-phases them. Freshness, quiet hours and snooze stay on the app's wall clock, and fixed-date renders map their app-clock date onto it. The epoch is set when the marker first appears for the current incident: for a new incident at its burst start, at baseline when ambient first starts.
- **What never resets it:** a burst, a tier change, hiding and revealing, and polls.
- **Entry.** The static→ambient entry is the only re-seat. At the entry's start the epoch moves so that `u = staticPhaseMs` (2.3 s). At that phase the ambient sweep angle equals the static angle (−105°), so the entry starts exactly on the static frame.
- **Loop.** Every ambient period divides 2.4 s: sweep 2.4, flame waves 0.8 and 1.2, lean 2.4, smoke life 2.4, smoke stagger 0.8. So `ambient(u) = ambient(u + 2.4 s)`. That is 24 keyframes at 10 fps, with a duplicate of phase 0 at 2.4 s.

### Burst

- **Length:** 6 s, with 30 fps keyframes from the burst start `u0`:
  - a 300 ms opacity fade-in from 0, eased with `cubic-bezier(0.2,0.8,0.2,1)`. Flame heights are not scaled. For a new incident every layer fades in, including the siren. On a tier rise only the newly added layers fade in. Layers already shown stay fully opaque, so the siren never blinks out;
  - **start blend:** over the first 600 ms every parameter is interpolated from its ambient value at `u` to its burst value. So a tier rise from ambient doesn't snap the layers already shown. "Ambient" here is ambient as Core Animation shows it: for the flames, the linear interpolation between the ambient keyframes on the fixed 0.1 s grid of `u` (see the settle);
  - full burst motion;
  - **settle:** over the last 600 ms every parameter is interpolated back to its ambient value. At 6 s the burst equals `ambient(u0 + 6 s)` as keyframed, exactly. The preview tool checks this pixel for pixel.
  - **Off-grid tier rises (dev-179).** A new incident starts at `u0 = 0`, so its burst starts and ends on the ambient keyframe grid. A tier rise starts at any `u0`. Between two ambient keyframes the exact flame formula and Core Animation's linear interpolation differ by up to about 0.71 canvas units (measured by the route A spike at `u0 = 3.37`, critical, 256). So the burst's ambient term for the flames is the interpolated keyframes, not the formula, and the burst's first and last values equal what the ambient animation shows at that instant. On the grid the two are identical. Unit tests check both joins at off-grid `u0`, and the native tree shows no step across either.
  - **Start on the grid, prepared ahead (dev-179).** The app starts a burst on the first ambient keyframe at least 0.1 s after the event (`u0` a multiple of 0.1 s), so its keyframes are built and committed before its first frame and no fade-in frame is skipped. Until then ambient plays and the layers that fade in are held at opacity 0. A new incident therefore starts at `u0 = 0.1`, not 0, which is still on the grid.
  - **A second event during a burst (dev-179).** An event while a burst is pending or running replaces it without changing anything on screen at that instant. A pending burst keeps its prepared start and also fades in what the new event adds. A running burst keeps its current burst weight: its timeline is re-seated so the start blend, plateau or settle carries on from the same weight, and it then runs at least 5.4 s from the event. Layers it was fading in keep their own fade, and layers new to the tier fade in from the next grid start, as above.
- **What starts a burst** (only while `animate` is true):
  - first confirmation of a new unresolved incident;
  - any upward tier change of a known open incident: minor→major, minor→critical or major→critical. It plays once per tier reached for that incident id.
- **What stays silent (no burst):**
  - tier drops;
  - reaching a tier again that the incident already reached (critical→major→critical);
  - reopens;
  - baseline at first sync or after an account/scope change;
  - a noncomparable reconnect;
  - an unchanged poll;
  - any event while `animate` is false.

  Silent events land in ambient (or the static frame while suppressed). A marker that is already active at baseline starts in ambient, with no fade-in and no burst.
- **Flames:** shape only. Colours and alpha stay constant. The burst flicker uses the ambient periods: waves of 0.8 s and 1.2 s and a 2.4 s lean. Its range is narrower than ambient's (height 0.86–1.00, lean ±6 units) and the nested layers move together (no lag).
- **Beacon:** the sweep turns at the ambient rate, once every 2.4 s. During the burst it is a little brighter (alpha 0.42 against 0.38). Its angle is the same function of `u` in every mode, so it never jumps.
- **Siren:** the glow and lamp pulse once per sweep turn, as in ambient.
- **Smoke:** the ambient puff stream (see below).
- **Other gestures:** the burst does not trigger the #29 mascot gesture and runs independently of it.

**What #179 changed in the burst, and why.** The flash margin (≤ 2 flashes/s per 8 pt cell, see [Accessibility](#accessibility)) fails at 256 pt light for major and critical if the burst runs faster than ambient. The preview tool measured 3/s with a 1.2 s and with a 1.6 s burst sweep, with the original 0.6/0.8 s flame waves, and with a 1.2 s burst lean. So the burst no longer speeds up. It now announces a new incident through the fade-in, the brighter sweep and the fuller flames, and it keeps the ambient rhythm. Beta 8's burst flicker (0.42/0.61 s waves, 0.9 s lean, 1.2 s sweep) is retired.

### Ambient loop

The values are in [`incident-marker.json`](incident-marker.json) under `ambient`.

| Layer | Tiers | Ambient | Burst, for comparison |
|---|---|---|---|
| Beacon sweep | all | one clockwise turn every 2.4 s, alpha 0.38, angle −90° + 150°/s × u | the same turn, alpha 0.42 |
| Siren glow | all | alpha 0.42–0.72 and radius 30–38 units. It pulses once per sweep turn and peaks as the sweep points straight up | the same |
| Siren lamp | all | a soft white highlight inside the dome (centre 28, 212; radius 13), alpha 0–0.3 with the same pulse | the same |
| Flames | major, critical | height 0.80–1.00 of each tongue (0.8 s and 1.2 s waves); lean ±7 units over 2.4 s (±10 at 64 pt). The mid and core flames lag the outer one by 0.12 and 0.24 of a cycle, so the inside of the fire moves too | height 0.86–1.00, lean ±6, no lag |
| Smoke | critical | a steady puff stream: 3 puffs per emitter, each living 2.4 s, 800 ms apart. Each puff's alpha rises from 0 over its first half of life (1.2 s), so puffs never pop in and fade in gently past the flames | the same |

**Why these values:**

- **Visible at 64 pt.** Flame height swings by 20% of the tongue, so the tall 64 pt flanks move about 5 pt. The lean is about 2.5 pt. The sweep crosses the whole left side every 2.4 s.
- **Calm, with a margin.** Flames change shape, never colour or alpha. The fastest periodic motion is the 0.8 s flame wave. Every layer, and every combination of them, stays at or below 2 flashes/s per 8 pt cell (see [Accessibility](#accessibility)).
- **Safe.** The peak flame height is the same as the burst's (factor 1.0), so `flames.maxTip` holds. The other layers never go beyond the burst's footprint, except the siren glow, whose radius grows to 38 (top y 176, far below the band).
- **Fits the helmet loop.** The helmet blinks every 2.375 s and the ambient loop repeats every 2.4 s. Neither has a strong beat, so they need no sync. The flash composites check three helmet offsets and all four helmet frames.

### Joining

All joins are parameter interpolations in the shared model. None is an image crossfade, except the smoke in the entry.

- **Burst → ambient:** the settle, as above. The burst's last keyframe equals ambient at the same `u`. Ambient animations take over at the burst end with no snap.
- **Ambient → burst (tier rise):** the start blend, as above.
- **Static → ambient (entry):** when suppression ends while the pet can be seen. Over 600 ms, at 30 fps keyframes:
  - the epoch is re-seated to `u = 2.3 s`;
  - the sweep starts moving from the static angle at the ambient rate;
  - beacon alpha, glow, lamp, and flame height and lean ease linearly from their static values to ambient;
  - the four still puffs fade out while the puff stream fades in.

  The entry's first frame equals the static frame pixel for pixel. There is no fade-in and no burst.
- **Ambient → static:** immediate, as described under [Eligibility](#eligibility). There is no crossfade.
- **Hidden → shown:** ambient at the current `u`, with no replay, no fade-in and no entry.
- **Tier changes without a burst:** a tier drop removes layers at once, as today. A silent tier rise adds the new layers at once, already in ambient motion at `u`.
- **Entry interrupted by a burst:** a tier rise during the 600 ms entry starts its burst at once. The start blend begins from the ambient values, so layers that were still mid-entry may snap by up to the remaining entry difference. This is the only allowed snap. It is rare, small, and the same as Beta 8's static→burst start.

## Static frame

The static frame is used only under suppression: Reduce Motion, quiet hours and snooze. It is the shared model at `still`:

- the siren lit with its glow (no pulse, alpha 0.6, radius 34);
- the beacon frozen at −105°, pointing up the left margin, away from the count, at alpha 0.34;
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
- **Reduce Motion** (system or app), quiet hours and snooze draw the static frame (see [Eligibility](#eligibility)).

### Flashing (WCAG 2.3.1, with a margin)

WCAG allows 3 flashes in any 1 s. **The design limit is 2**, at every size, tier and appearance, for both general and red flashes. Moving bright edges count even at constant opacity.

- **General flash:** a pair of opposing changes in relative luminance of at least 0.1, where the darker state is below 0.80.
- **Red flash:** a pair of opposing changes of at least 20 in 320 × max(0, R − G − B) (linear RGB), where one side is saturated red (R ≥ 0.8 × (R + G + B)). This is the WCAG 2.1 working definition that Stream C's tool uses.

Two independent measures:

1. **Design probe** (`render-incident-preview.swift`, normative for the design):
   - the mean linear colour of every 8 × 8 pt cell of the marker, over the panel background, on a 4 pt grid, measured for general and red flashes;
   - the mascot is left out, which is the worst case;
   - frames are what a keyframed renderer holds: the burst and the entry at 30 fps, then two ambient loops at 10 fps, plus two loops of ambient on its own;
   - single-pixel general flashes are reported for information, since a moving 1 pt rim turns a pixel twice each time it passes.
   - **every placement** (`checkFlashPlacements`, since the #179 flash retune): the same 8 pt cell at every 1 px offset, so the result doesn't depend on where the grid sits. It draws at the native export's density (64 and 128 pt at 2×, 256 pt at 1×). It covers ambient as Core Animation shows it (linear between the 10 fps keyframes) and as held keyframes, the burst and the entry, all sampled at 30 fps. A margin case runs 256 pt light critical at 2×, at 60 fps, with a burst at an off-grid u0 (3.43 s) and both transition thresholds 10% lower.
2. **Stream C's `flash-check.swift`** (`research/179-flash-check` @082a488) on full-cadence PNG composites from `flash-composites.sh`. It works per pixel and reports general and red flashes in every sliding 1 s window, plus the share of the 341 × 256 reference field that flashes. The composites include the mascot and the panel background. Each case is one panel at native size: both skins, light and dark, 64/128/256, all tiers. The cases are:
   - the real new-incident join (0.5 s of mascot alone, the 6 s burst, then two ambient loops) at three helmet offsets;
   - the static→ambient entry;
   - the ambient loop with `--loop`, so the seam is included, under each of the four helmet frames.

**Design probe, worst 8 pt cell, general / red flashes per second.** Each value is the worst over three timelines: burst then ambient, entry then ambient, and ambient alone.

| Size | Light minor | Light major | Light critical | Dark minor | Dark major | Dark critical |
|---|---|---|---|---|---|---|
| 64 | 1 / 0 | 1 / 1 | 1 / 2 | 0 / 0 | 1 / 1 | 1 / 2 |
| 128 | 1 / 0 | 2 / 2 | 2 / 2 | 0 / 0 | 1 / 2 | 1 / 2 |
| 256 | 1 / 1 | 2 / 2 | 2 / 2 | 0 / 1 | 1 / 2 | 2 / 2 |

Single pixels reach 4/s at most (information only).

**Every placement** (`checkFlashPlacements`): all 18 cases (3 sizes × 2 appearances × 3 tiers) and the margin case PASS, at most 2 general / 2 red per 8 pt cell. See [`preview-report.txt`](previews/preview-report.txt).

**flash-check composites:** 288 of 288 cases PASS (both skins × light/dark × 64/128/256 × 3 tiers × 8 cases). After the #179 flash retune, the worst single pixel shows 5 general and 5 red flashes in a 1 s window (was 6 and 5). Those pixels sit on moving flame and rim edges. At most 0.03% of the reference field has more than 3 flashes in any window (the pass line is 25%). At most 9.86% flashes at all (was 10.66%). The full table is in [`previews/flash-check-report.txt`](previews/flash-check-report.txt).

**#179 flash retune (smoke fade-in).** The design grid above passed at 2/s, but the native frame export (#181) showed that the result depended on where the grid sits. Light critical reached **3 general flashes/s** at some cell placements: 256 pt on the design grid, and 128 pt and 256 pt when every placement is checked. The design tool's own frames show the same. Red flashes stayed at 2 or fewer.

- **Cause: smoke.** With smoke off, every placement measures 2/s or fewer. Changing the flame height and lean doesn't fix it, and neither does the beacon. Each puff leaves its emitter fast (the eased rise) and reached full opacity in 0.36 s (15% of its life). In light mode it is a dark grey over a light panel. In the notches between the flank tongues (around units 4,130; 218,134; 236,130), that fast darkening adds a third pair of transitions to the flames' own two.
- **Change: one value.** `ambient.smoke.alphaInFraction` goes from **0.15 to 0.50**, so each puff fades in over its first 1.2 s. That is on the 0.1 s keyframe grid, so the keyframes now include the peak exactly.
  - Puff positions, radii, stagger, life, count and phase are unchanged. So is every flame, beacon, siren, timing and join value.
  - The static frame and the palette are unchanged.
  - The keep-out and the clearance still hold: alpha only goes down.
  - What you see: the smoke still rises from both flanks on the same rhythm. It is fainter near the flames, and each puff peaks at 0.50 of the token alpha (was 0.85), halfway up its rise. Peak puff opacity is 0.35 in light (was 0.60) and 0.28 in dark (was 0.47).
- **Why this value.** The smallest values that pass are 0.40 at the tool's density and 0.50 with margin. The margin case is 2× at 256 pt, sampled at 60 fps, with the transition thresholds 10% lower. The alternatives either failed or needed two changes:
  - light smoke alpha 0.50 alone still failed at 256 pt;
  - softer puff edges failed;
  - 0.40 plus light smoke alpha 0.55 passes the margin case, but changes the palette and the static frame too.
- **Evidence:** [`previews/flash-retune-matrix.txt`](previews/flash-retune-matrix.txt). It covers every tier, appearance and size at 1× and 2× (64 pt at 2× only), at 30 fps and in the margin configuration. The baseline is over the limit only for light critical at 128 and 256 pt. The candidate is within 2/s in all 240 timeline results.
- **Not chosen:** the earlier fallback, a 1.2 s stagger with 2 puffs per emitter. It changes the smoke's rhythm and puff count, so it is not a minimal change.
- **Join check.** `checkJoin` now also allows a join to move as much as steady ambient. With gentler smoke, the steady burst moves less. The entry's last frame (ambient at static weight 0.05) changed less than before (238,207 vs 257,603), but came out 1% above the new steady-burst value (235,263). Steady ambient is 263,423.

Don't relax the measure. If a native placement still measures 3, report the cell and timeline. The next lever is a lower light smoke alpha, which needs a palette change.

## Renderer timing

These rules bind route A (Core Animation). Route B uses the same model and keyframe grid, drawn by a timer.

- **One epoch.** Hold one host-time epoch per marker. Map it to each layer's timebase with `layer.convertTime(_:from: nil)` when setting `beginTime`. Never assume layer time equals host time.
- **Ambient animations.**
  - Each ambient animation is a keyframe animation with `duration` 2.4 s and `repeatCount = .infinity`.
  - It carries 25 `values`: `u` = 0, 0.1, …, 2.4 s, where the last duplicates phase 0.
  - Set explicit `keyTimes` k/24, `calculationMode = .linear`, and no timing functions.
  - Phase it with `beginTime` (converted) and `timeOffset = u mod 2.4` at the moment it starts.
- **Smoke puffs.** Each puff layer gets its own animations (position, scale, opacity) over its own life of 0→1. Its explicit offset is `emitter.phase × stagger + k × stagger`, so that the puff respawns exactly at its repeat boundary and never interpolates from top to bottom. The offsets are multiples of 0.1 s.
- **Flame paths.**
  - Use one `CAShapeLayer` per nested scale. The outer layer carries the 1 pt rim as its stroke.
  - Every keyframe path has the same topology: for each tongue in json order, one `move`, two cubic `curve`s and a `close`, with the same winding (left base → tip → right base).
  - Every tongue is always present. Never skip or merge a tongue, even when it is short.
  - Under that topology, Core Animation's interpolation is linear in every control point. So every interpolated flame lies between its two keyframes, and the tip bound (`flames.maxTip`) and the keep-out hold between keyframes too. The preview tool also draws the instants halfway between keyframes, with stroke and glow, and checks them.
- **Beacon.** One rotation animation per epoch, at the ambient rate (`−90° + 150°/s × u`), shared by the burst, the entry and ambient. Its opacity has its own keyframes (0.42 in the burst, 0.38 in ambient, blended).
- **Burst and entry.**
  - These are one-shot keyframe animations at 30 fps: 181 values over 6 s for the burst and 19 values over 600 ms for the entry, with explicit linear `keyTimes`.
  - Add the ambient animations in the same transaction, with `beginTime` at the burst or entry end and the matching `timeOffset`. Before that time they are inactive, and from then on they replace the one-shot animations on the same key paths.
  - The app does no work at the handoff. There is no completion handler and no timer.
- **Values at the joins.**
  - The burst's last keyframe equals ambient at the same `u`, including the beacon angle, which is one shared function of `u`.
  - The entry's first keyframe equals the static frame.
  - The preview tool checks both pixel for pixel.
- **Frame rate.** Set `preferredFrameRateRange` on each animation: 8–10 fps, preferring 10, for ambient, and 30 for the burst and the entry. This is a preference only. Whether the window server honours it for a non-key `NSPanel` is unverified (see the spike under [CPU plan](#cpu-plan)).
- **Fixed-date snapshots** (QA renders, `SnapshotRenderer`, render-check) evaluate the shared model at the given date. They either set static layer model values with no animations or draw an offscreen CoreGraphics composite. They never read presentation layers, and they never depend on wall-clock time.
- **Suppression** sets explicit static model values, then removes the animations, in one `CATransaction` with `setDisableActions(true)`. Removing animations alone would leave whatever the model values happened to be.
- **Never re-add animations** from SwiftUI `body`/`updateNSView`, idle or hover. Only the eligibility recompute, a burst start, a tier change, or a size, skin or appearance change may add or replace them. Those changes are idempotent: re-adding at the same epoch and phase changes nothing on screen.

## CPU plan

### Why Beta 8's drawing path can't carry the ambient loop

In Beta 8 the marker is a SwiftUI `Canvas` inside `MascotView`'s `TimelineView`. Every marker frame re-evaluates the whole mascot scene (art, labels, effects) and makes the hosting view update. #174 measured that a redraw is mostly AppKit and SwiftUI host work, not our drawing.

Stream A measured continuous critical drawing on that path at 46.93, 58.40, 66.14 and 111.88 M instructions/s at 8, 12, 15 and 30 fps. That is 4.4× to 10.4× the critical budget. No frame rate on that path fits.

**Requirement:** marker frames, burst included, never re-evaluate or invalidate the SwiftUI mascot scene.

- `markerBursting` no longer drives `MascotView`'s timeline.
- The helmet loop keeps its own idle schedule.
- The burst, like ambient, runs in the marker's own layer tree.

### Route A (recommended): animations run by Core Animation

- **Own view.** Move the marker into its own layer-backed `NSView`, behind the hosting view in the same panel, clipped to `IncidentMarker.frame(in:)`. All effects, glow included, stay inside that clip. Put the whole marker, burst included, in one layer tree, so there are never two renderers to keep in step.
- **Layers:**
  - **Beacon:** one pre-rendered feathered wedge image, turned by the rotation animation.
  - **Siren:** the body is a static image. The glow layer pulses in opacity and scale, and the lamp layer pulses in opacity, all keyframed from the shared model.
  - **Flames:** one `CAShapeLayer` per nested scale with path keyframes, as in [Renderer timing](#renderer-timing).
  - **Smoke:** one layer per puff, all sharing one pre-rendered three-lobe image.
- **App work.** Between state changes the app does no work per frame, because the window server plays the animations. The app rebuilds animations only on the triggers listed under [Renderer timing](#renderer-timing).
- **One-time costs.** Measure the setup separately from steady state: rasterizing the wedge, puff and siren images, building the 25/181 paths, and the first commit. Keep these one-shot transitions out of steady-state windows.

### Route B (fallback): only the marker redraws, at 10 fps

- The marker gets its own view and layer, as in route A. A 10 fps timer with leeway draws into that layer only and never touches SwiftUI. It runs only while `animate` is true.
- Cache whatever doesn't move as images: the siren body, the wedge and the puff. Each frame then only composites them with transforms and fills three flame paths.

### Spike before implementation

Route A's feasibility is unproven. `preferredFrameRateRange` is only a preference, and how the window server treats Core Animation animations in a non-key, non-activating `NSPanel` is unverified. A spike must show the following, measured as below:

- the delivered frame rate;
- app instructions per second;
- WindowServer CPU;
- zero app wakeups per marker frame, in steady ambient and during the burst.

The spike is the look build for Chris. If look approval is by GIF, dev-179 does it as a separate spike before implementation. If route A misses, try route B before lowering the frame rate.

### Budget and measurement

Use Stream A's runner and method (`research/179-cpu-baseline` @948b80f, `cpu-baseline.py`):

- release builds with non-production bundle suffixes;
- `--fixtures`, an isolated `--defaults-suite` and `--reset-settings`;
- 25 s warm-up and 60 s windows;
- 3 alternating rounds, reporting medians;
- retired instructions (`proc_pid_rusage`) as the metric.

Re-measure Beta 8 (`8ef9580`) alongside the candidate on the same machine state. Don't reuse Stream A's numbers from a different state.

| Scenario | Beta 8 median (Stream A) | Pass |
|---|---|---|
| Minor, visible (ambient) | 8.80 | ≤ **11.00** M instr/s |
| Major, visible (ambient) | 8.63 | ≤ **10.79** |
| Critical, visible (ambient) | 8.59 | ≤ **10.74** |
| Critical, pet hidden | 2.97 | ≤ **2.97** (≤ Beta 8) |
| Critical, panel fully occluded | n/a | ≤ the hidden case + noise; zero marker animations |
| Critical, Reduce Motion on | 8.59 (static) | ≈ Beta 8 |
| No incident | 5.85 | within noise of Beta 8 |
| Major → critical burst | 120.38 | reported, not budgeted; expected far lower, since the burst no longer redraws SwiftUI |

**For every case, report:**

- the app's instructions/s;
- the WindowServer CPU time delta (`ps -o cputime` over the same window);
- the delivered marker frame rate (for example from a `CADisplayLink` or `CAMetalLayer` probe on the marker layer, or Instruments Core Animation FPS on a scratch build);
- the one-time setup cost, measured separately.

The process counters exclude compositor and GPU work, which is why WindowServer is reported too. Anything above the budget needs PM sign-off.

**Critical setup.** Only the Debug menu can inject critical today, and the delegates may not use synthetic clicks. Stream A's `cpu-baseline.py` already seeds the tiers through temporary hooks. Reuse it, or add a dev-only launch hook that is ignored under the production bundle ID.

## Test matrix

This binds dev-179 (unit, logic and regression tests, plus native mask and snapshot checks) and qa-179 (functional checks on the built app). Every case is clock-driven with an injected clock. Where a case says *mid-burst* and *mid-loop*, test both.

| Area | Cases | Expected |
|---|---|---|
| Source lifecycle | baseline with an active incident; new incident; tier rise and drop; re-reach a tier; reopen; resolution; noncomparable reconnect; unchanged poll | burst only for new incident and first rise per tier; all others silent and land in ambient (or static); resolution removes the marker |
| Freshness | stale/offline expiry while visible and while hidden; fetch failure and recovery; resumption after recovery | stale or failed: marker not shown, animations removed; recovery to the same incident: ambient at current `u`, no burst, no replay |
| Eligibility | initial attach; order out/in; hide/show mascot; fully occluded and uncovered; Space change; display sleep/wake; system sleep/wake; session resign/become active; app deactivate while the panel stays visible (must keep animating) | the predicate recomputed each time; a wake or become-active alone never restarts motion; no burst created while ineligible; reveal = ambient at current `u` |
| Suppression | app-only Reduce Motion; system-only Reduce Motion; quiet-hours start and end boundaries; enabled snooze start/expiry; legacy stored snooze with the feature disabled | immediate static model values (meaningful still, pixel-equal to the static frame), zero animations, burst consumed; on end: entry then ambient; entry first frame = static frame |
| Mascot schedule | packed, placeholder and held poses; overlapping clips and gestures; hover | the marker keeps its own clock; held poses never freeze the marker; the mascot timeline is not driven to 30 fps by the marker |
| Wakeups | hidden, occluded, suppressed, steady ambient, during the burst | zero marker timer fires and zero SwiftUI scene invalidations caused by the marker; no animations attached while hidden or suppressed |
| Determinism | fixed-date snapshots at burst, settle, entry and ambient instants | equal to the shared model at that date, independent of wall clock and of presentation layers |
| Native mask | both skins; 64/128/256; 1x and 2x; a full ambient loop at 60 samples/s, the burst and entry at 30 fps, every keyframe midpoint, and the extrema (max tip, max glow radius, highest puff) | zero marker pixels above y 64, zero overlap with the DEMO and `99+` slots, at least 2 pt label margin |
| Spec drift | json ↔ Swift constants; mutation of the json and of the keep-out test | drift test and keep-out test fail on mutation |
| Joins | burst end vs ambient at the same `u`; entry start vs static; seam `u` vs `u + 2.4 s` | equal (pixel or value) |
| Flash | the built app's frames (dev's `incident-marker-frames` export) across the join, the entry, the seam and the escalation, both skins, light and dark, 64/128/256, through `flash-check.swift` and `incident-marker-flash-cells.swift` on the design grid and with `--step-px 1` | ≤ 2 general and ≤ 2 red flashes/s per 8 pt cell at every placement; flash-check PASS |
| CPU | the [Budget and measurement](#budget-and-measurement) table | within budget, with WindowServer and delivered fps reported |

Unit tests cover the predicate, the transitions and the model. QA covers the built-app rows (eligibility, suppression, mask, flash and CPU) functionally and reports offscreen and live evidence separately.

## Previews

The `previews/` folder holds design previews. They are not native MascotView renders and not live desktop captures, and DEMO and the count label are not drawn in them. [`preview-report.txt`](previews/preview-report.txt) lists every file and check.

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
- **Join** (`join-128-light.gif`): a new minor, major and critical incident, side by side. The 6 s burst is shown at 15 fps to keep the file small, then one ambient loop follows. The checks use every frame at 30 fps.
- **Flash composites:** not committed. `flash-composites.sh` renders them into a scratch folder, runs `flash-check.swift` on each case, deletes the frames and writes [`flash-check-report.txt`](previews/flash-check-report.txt).

The panels are clipped like the native marker, to the panel's full width. At 64 pt the 96 pt panel's gutters show the edge of the sweep and the siren glow, as they already do in the app.

GIF frame timing is only approximate in some viewers, so live review with Reduce Motion off still judges motion quality.

Regenerate (build with optimization; the previews and checks take about 2–3 minutes, and the composites about 30):

```sh
swiftc -O -o /tmp/render-incident-preview docs/design/incidents/render-incident-preview.swift
/tmp/render-incident-preview "$PWD" docs/design/incidents/previews          # add `checks` to skip the images
git fetch origin research/179-flash-check                                    # flash-check.swift @082a488
sh docs/design/incidents/flash-composites.sh "$PWD" /tmp/flash-composites
```
