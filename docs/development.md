# Development

GitHub Pet is a native macOS menu-bar app (SwiftUI + AppKit) built with Swift Package Manager.
It needs no Xcode project, and Xcode itself is optional.

## Requirements

- macOS 13 or later (developed on Apple silicon).
- Swift 5.10 or newer. Either Xcode 16+ or the Command Line Tools (`xcode-select --install`) will do.
- Optional: [GitHub CLI](https://cli.github.com) (`brew install gh`), signed in with `gh auth login`.
  You only need it for the live data source. Fixtures work offline.

## Build, test, run

```sh
swift build                       # debug build of the library and app
scripts/test.sh                   # swift-testing suite (see note below)
scripts/build-app.sh              # release .app -> .build/app/GitHubPet.app
scripts/test-update-build.sh      # Sparkle packaging regression (debug builds, ~1 min)
scripts/package-zip.sh            # universal .app + ZIP + .sha256 -> .build/dist (self-verified)
scripts/readme-screenshots.sh .build/app/GitHubPet.app   # offscreen Demo renders -> docs/screenshots/beta-5 (pass a folder to write elsewhere)
open .build/app/GitHubPet.app     # launch (menu-bar icon + mascot, no Dock icon)
```

`scripts/test.sh` runs `swift test`. If only the Command Line Tools are installed, SwiftPM can't find
swift-testing on its own, so the script adds the CLT framework search paths and turns off the CLT
copy of the Testing/Foundation cross-import overlay, which is incomplete. If you have Xcode,
a plain `swift test` works too.

Updates (Sparkle, the appcast, QA build overrides, release steps) are covered in [updates.md](updates.md).

`scripts/build-app.sh [debug|release] [--universal]` puts the bundle together from the SwiftPM
binary and an `Info.plist` with `LSUIElement` set, compiles `assets/app-icon/AppIcon.iconset` into
`Contents/Resources/AppIcon.icns` with `iconutil` (`CFBundleIconFile` = `AppIcon`; the `.icns` is generated,
not committed), then ad-hoc signs it (`codesign -s -`). It isn't
notarized or Developer ID signed. `--universal` builds arm64 and x86_64 separately with `--triple`
(SwiftPM's multi-`--arch` build needs Xcode's xcbuild) and merges them with `lipo`. The version
(`CFBundleShortVersionString`) comes from the `VERSION` file; the build number (`CFBundleVersion`)
is the commit count from complete Git history. A shallow or missing Git checkout is rejected
before compilation; for a shallow clone, run `git fetch --unshallow` first.
`GitHubPetSourceRevision` in the signed `Info.plist` records the full checked-out commit SHA.

`scripts/package-zip.sh` builds the universal app, zips it with
`ditto -c -k --sequesterRsrc --keepParent` as `GitHubPet-<version>-<shortsha>-universal.zip`, writes
the `.sha256` beside it, then unpacks a copy and checks the checksum, signature, version, build
number, architectures, app icon (`scripts/verify-app-icon.sh`) and bundled pack. CI uploads both files as the **GitHubPet-app** artifact
(14 days for PRs, 90 for `main`). `scripts/intel-smoke.sh` runs the x86_64 slice under Rosetta
(skipped, and says so, where Rosetta is absent). End-user steps are in [install.md](install.md).

On PRs, CI first builds/tests GitHub's combined branch, then checks out the exact PR head with
full history for packaging and render checks. The ZIP's short SHA and the bundle's full SHA
therefore identify the source actually packaged. CI asserts that checkout and history before
packaging. `scripts/test-packaging.sh` exercises full and depth-1/depth-2 clones without compiling
the app, proving shallow histories fail before reaching Swift, and that the icon verifier rejects a
missing, empty or invalid `AppIcon.icns`, a wrong `CFBundleIconFile` and `LSUIElement` not true.

`swift run GitHubPet` also works for quick iteration.

## Layout

| Path | Contents |
|---|---|
| `Sources/GitHubPetCore` | UI-free logic: inbox engine, event baseline/dedupe, settings, quiet hours/snooze, `gh` client, link safety, mascot pack validation |
| `Sources/GitHubPet` | App: `MenuBarExtra` inbox, Inbox and Settings windows, transparent mascot `NSPanel` |
| `Tests/GitHubPetCoreTests` | swift-testing suites for everything in Core |
| `scripts/` | `test.sh`, `build-app.sh`, `package-zip.sh`, `intel-smoke.sh` |

## Behaviour contracts

### GitHub access
- Every GitHub call goes through the user's installed `gh`, launched with `Process` and an
  explicit argv. No shell, no stdin, and a 20-second timeout. GitHub Pet never reads,
  stores or asks for tokens, and has no OAuth or GitHub App flow of its own.
- `gh` is looked up via `GITHUB_PET_GH_PATH` if that's set (it's then the only candidate),
  otherwise `/opt/homebrew/bin/gh`, `/usr/local/bin/gh`, then the absolute `PATH` entries.
- `gh auth status --hostname github.com`: exit 0 means signed in. Exit 1 or 4, or "not logged in"
  on stderr, means **Not signed in to GitHub CLI** (hint: `gh auth login`). No executable means
  **GitHub CLI not found** (hint: `brew install gh`).
- Live data comes from ONE `gh api graphql` request returning the viewer's login and two
  searches, `is:pr is:open review-requested:@me` and `is:issue is:open assignee:@me` (the same
  items, order, URLs and dates as `gh search prs/issues`), each capped at 30. One token answers the
  whole request, so the account and the items can't come from different accounts. If one search
  fails, or reports more matches (`issueCount`) than it returned, the snapshot is *partial*. If both
  fail, or the response is unusable, it's an *error*.
- Every `gh` child runs with `GH_HOST=github.com`, so a shell configured for another host can't
  make searches disagree with the github.com auth check. Output is read without blocking, and
  both pipes are closed on EOF, the collector deadline or a timeout, even if a descendant still
  holds them open.
- Custom mascot packs: only regular files are read (opened non-blocking, so a FIFO can't stall
  launch), PNG header dimensions are checked before any decode, and a state with too many frames
  is rejected before any of its files are opened.

### Data quality and events
- States: Loading, Up to date, All clear, Partial data, Stale (no success for 10 min),
  GitHub CLI not found, Not signed in, Error. Only *Up to date* and *All clear* mean the count is
  known. Unknown, partial, stale and failed data is never shown as an empty inbox.
- Badge (mascot and inbox header): `N` only for a fresh, complete count; `N+` for partial data;
  `?` whenever the count is unknown (loading, stale, error, CLI missing, signed out). There's no
  badge only for a verified, fresh, empty inbox. The menu-bar accessibility label states the count
  and its quality, for example "GitHub Pet, Demo data, at least 3 items, some sources unavailable".
- **Demo**: fixture data is always identified as Demo. The menu bar shows `DEMO` next to the icon,
  the inbox header shows a DEMO tag and an explanatory line, every row subtitle starts with
  "Demo", the hover summary starts with "Demo data (fixtures)", the mascot shows a DEMO tag, and
  the accessibility labels say "Demo data". Privacy mode never hides it. The opt-in
  `--simulate-monitoring-scope` launch is Demo too, but it is not fixtures: its explanatory line
  reads "Simulated scope (demo): …" and its hover says "Demo data (simulated scope)".
- Refresh during an in-flight GitHub CLI poll reads "Refreshing…" and is queued once, then runs
  after that reply lands. A source, account or scope change in the meantime drops the queued
  request, since that change already started its own poll. Waking the Mac refreshes the live source
  once, after 5 s, with repeated wakes collapsed. Snapshot and simulated launches don't observe wake.
- Switching the data source clears the inbox to Loading. Rows, counts and baseline from the
  previous source are never shown as the new source's data, and a slow fetch from an earlier
  session is discarded.
- Each GitHub CLI poll's response names the signed-in account (`viewer.login`, compared in memory
  only, never shown, logged or stored). If `gh auth switch` changes it, the baseline, unread
  markers and clips are reset, so the new account's existing items are not announced as new.
- Unread markers are pruned only after a complete snapshot. A partial snapshot (a failed source)
  keeps them, since recovery does not re-announce those items.
- Items are keyed by stable IDs such as `reviewRequest:owner/repo#12`.
- Your open PRs (#9) come from one more search per inclusion (`authored<i>`: `is:pr is:open
  author:@me archived:false`) with `isDraft reviewDecision mergeable` and the head commit's `oid` and
  `statusCheckRollup { state }`. Only PRs needing action become rows: changes requested, CONFLICTING,
  or rollup FAILURE/ERROR ("Checks failing": any check, not only required ones). Drafts, other states and
  `UNKNOWN` mergeability are waiting on others: `ScopedPollResult.waiting` rows (with why in `attention` and no
  event keys) that `RepositoryScopeSession` keeps as last known and the Inbox lists in the collapsed Waiting on
  others group (#148), never a Needs you row, badge, mood, event or alert. Each PR is one row with the stable ID `authoredPullRequest:<nodeID>`, and
  each reason has a stable event key (`#changes`, `#conflict`, `#checks@<head OID>`) persisted as a digest.
  The authored search asks for one changes-requesting review's ID and submission time. A distinct review
  can announce once when its timestamp is strictly later than the last verified review in a comparable
  snapshot. Losing or regaining review detail is silent. The baseline stores a bounded collection of
  comparison records with digests and timestamps. Losing or regaining an existing reason and comment
  churn are silent. Disagreeing overlapping inclusions or malformed review data make the poll Partial.
  `ScopeQueryPlan.categories` is the table to extend, and `categoriesVersion` is part of the baseline key.
  Bumping it makes a relaunch re-baseline silently.
- The first complete snapshot sets the baseline and fires no events. Unchanged polls never fire
  again. An ID fires at most once, even if it disappears and comes back.
- A snapshot only counts as comparable if the previous one was complete and is still fresh at
  the time of the new poll (checked directly, not via a timer). Recovering from an error, from
  stale data or from a partial snapshot records IDs silently, so nothing is replayed on reconnect.
  New IDs are decided before the tracker records anything, so eviction can't make existing IDs
  look new.
- The baseline survives relaunches (#12): `GitHubPet.event-baseline.v1` in the launch's defaults
  domain (`--defaults-suite`, or the in-memory domain of snapshot and simulated launches) holds
  only truncated SHA-256 digests of seen IDs (at most 1024, 64 KB), a digest of the
  source/account/scope session, the quality tag and the last success time. A relaunch stays
  Loading until a poll lands. If the record was complete and at most 24 hours old, the first
  complete snapshot is comparable: items that arrived while the app was quit fire once, seen ones
  never. Partial, stale, error, signed-out or older records re-baseline silently. A record from
  another source, account or scope, or a corrupt, oversized or other-version one, is removed.
  `--reset-settings` and Reset baseline clear it.
- Event gestures (#29): one batch of new events plays one gesture, led by its most severe event;
  events arriving while it plays merge into it (no restart, no queue, no backlog). An urgent batch
  preempts an attention gesture, which is not replayed. Attention plays the finite "friendly
  double wave" (docs/design/notifications/attention-storyboard.json): frames 00/01/02/01/02/03 over
  1.9 s with an eased ±5° art-layer lean about the ground anchor; urgent keeps its 2.0 s one-shot.
  Without a gesture, idle loops and attention/urgent hold their static pose. Gestures are
  suppressed (never replayed) under Reduce Motion, snooze and quiet hours, and cancelled if one
  of those starts mid-gesture. All timing uses the app clock. While the art leans, the count keeps
  tracking it (exact-angle contour from outline points precomputed at load, plus a resampling
  reserve of 0.5 pt at 2× and 1.5 pt at 1×); DEMO and the panel stay put; the hover summary
  re-aims only when the gesture starts and ends, clearing the swept outline meanwhile.
  render-check drives the live model (one gesture, merge, end, Reduce Motion) and writes
  `gesture-{64,128,256}.png` filmstrips and `near-touch-*.png` contact sheets.

### GitHub service incidents (#11)
- Source: GitHub's public Statuspage API, `https://www.githubstatus.com/api/v2/incidents/unresolved.json`,
  fetched only when the data source is **GitHub CLI** (Fixtures mode uses demo incidents decoded from a
  Statuspage-shaped sample). It needs no sign-in, so it never uses `gh` or any token; authenticated
  GitHub calls stay with `gh`. URLSession is ephemeral with no cookies, credential store or cache;
  only `https://www.githubstatus.com` is allowed, redirects are refused, requests time out after 15 s,
  and bodies over 512 KB are abandoned while streaming. Decoding is strict: an unknown status or impact,
  a non-Statuspage ID or an unreadable date fails the whole fetch rather than shortening the list.
- Confirmed incident: status `investigating`, `identified` or `monitoring`, not resolved and not
  `maintenance` impact. Scheduled maintenance and resolved incidents are never shown as incidents.
- Quality is separate from the inbox's: *Checking GitHub status…* (unknown), *No active GitHub
  incidents* (fresh, verified none), *N active GitHub incidents* (fresh), *GitHub status is stale*
  (no success for 10 minutes) and *GitHub status unavailable: …* (failure). Only the fresh-none state
  says there are no incidents; stale and failed checks keep last-known incidents dimmed.
- Severity: impact `none`/`minor` → actionable (attention), `major`/`critical` → critical (urgent mood
  while the data is fresh or stale, like a critical inbox item).
- Events: deduped by incident ID. The first success, and the first success after an error or stale
  period, record incidents silently; a new ID on a comparable poll animates once. Updates revise rows
  silently. Escalation of a known open incident to a tier it has never reached (minor → major, minor →
  critical, major → critical) is announced once per tier, as urgent; downgrades and returns to a tier
  already reached are silent (#37 parity). Resolved incidents leave
  the list without animation, and a reopened ID is not announced again (even at a higher impact). Gestures follow the same snooze,
  quiet-hours and Reduce Motion rules as inbox events; privacy mode hides incident names.
- GitHub Status is public, so a `gh auth switch` re-baselines only the inbox; switching the data source
  resets both.
- Rows open only `https://www.githubstatus.com/incidents/<id>` (lowercase alphanumeric ID, no query,
  fragment, port or credentials).

### Incident marker (#37)
- Shown behind the mascot art only for a fresh, confirmed unresolved incident (`IncidentMarker.current`);
  loading, stale and failed status never show it. Tiers: `none`/`minor` → minor, `major` → major,
  `critical` → critical.
- Escalation parity: a known open incident rising to a tier it has never reached (minor → major,
  minor → critical, major → critical) emits one urgent event; returning to a tier already reached,
  downgrades, reopens and baseline/reconnect stay silent.
- Motion (#179, docs/design/incidents/incident-marker.md): one predicate,
  `animate = shown AND visible AND NOT suppressed` (`IncidentMarkerDriver`), gates both the burst
  and the ambient loop. `visible` is the panel ordered in and the mascot shown, occlusion visible,
  displays and system awake and the user session active (`MarkerVisibilityMonitor`); `suppressed` is
  effective Reduce Motion (system or app), quiet hours or snooze. Every trigger recomputes it from
  current state. While it holds the marker runs a 2.4 s ambient loop (10 fps keyframes). Each
  incident event starts a 6 s burst on the ambient rhythm, only while `animate` holds, on the first
  ambient keyframe at least 0.1 s ahead (prepared before its first frame, so no fade-in frame is lost); an event that
  can't play is seen and never replayed. The first 300 ms fades in, by opacity only, the layers that
  were not showing before (all of them for a first incident; flames on minor → major; smoke on
  major → critical). The first and last 600 ms blend parameters from and to ambient, so a burst
  starts and ends on ambient as Core Animation shows it (the 0.1 s keyframe grid, so a tier rise at
  any phase has no step). Tier changes reach the driver through `setTier`; the tier and its layers
  apply at once (a drop removes the smoke at once and starts no burst). While `animate` holds, the
  flame shape alone may blend, visually: the shape shown at the change (a tier's, or a blend caught
  part way) is held and crossfades into the new tier's live flames over 600 ms
  (`IncidentMarker.FlameBlend`; opacity unchanged; one install, no timer). Held, it does not flicker,
  so a tongue tip moves steadily instead of dithering across the cells in between (a blend of tongue
  geometry under the live flicker measured red 3/s at 256 pt 2x dark). A critical → major drop always blends, and a
  major → critical rise does while a burst is pending or running or a blend is under way (a
  re-escalation). A silent rise from steady ambient still shows the new tier at once. The blend
  keeps the 256 pt light drop and re-escalation within 2 flashes/s per 8 pt cell (PM, dev-179). Under suppression the marker shows its static frame as explicit model
  values with no animations; when suppression ends a 600 ms entry eases from the static frame into
  ambient. Hidden or occluded: no animations at all; reveal resumes ambient at the current model time.
- Rendering: the live marker is a Core Animation layer tree (`IncidentMarkerLayers` in
  `IncidentMarkerLayerView`, behind the hosting view). Animations are added once per state change and
  played by the render server, so the marker never redraws or invalidates the SwiftUI scene, not even
  during the burst. Fixed-date renders (QA renders, render-check) draw the shared model
  (`IncidentMarker.params`) at the given date with CoreGraphics (`IncidentMarkerView`), never
  presentation layers.
- Every layer is clipped to `IncidentMarker.frame(in:)`: the art square below the design keep-out
  (top 64 of 256 units) and below the whole label zone (`MascotLayout.labelRects`, including the
  count's lowest tracking position) less the minimum gap. render-check rasterises every tier from the
  live layer tree at fixed model values (static frame, every burst and entry keyframe, an ambient loop
  and every keyframe midpoint) against every pose's labels at 64/128/256 and 1×/2×: no shared pixels.
- Hover: a top line `GitHub incident: <name>` (public name, kept in privacy mode; `Demo` prefix for
  fixtures). The full hover previews one item fewer so its size, and placement, is unchanged; the
  compact hover stays at two lines. Menu-bar and mascot label: `…, N items, 1 active GitHub incident`.
  The badge counts actionable items only.
- Drawing: `IncidentMarkerDrawing` ports design's spec (docs/design/incidents/incident-marker.json,
  PR #38, #180): beacon sweep, smoke (critical), flames (major/critical) and siren, in the 256-unit art canvas,
  upright and ground-anchored, behind the art. Values live in `IncidentMarkerSpec.standard`; the
  drift test decodes the canonical json into the same type and fails on any difference
  (`GITHUB_PET_INCIDENT_SPEC=<path>` checks another copy; a missing file fails the test). The 64 pt size override applies to art below 96 pt.
- render-check writes `incident-<size>-<tier>-<static|burst-0.05s|burst-1.2s|ambient-0.6s|ambient-1.8s>[-dark].png`
  (90 files) for comparison with design's previews, and checks that no marker pixel lands in the
  keep-out band.
- Native frames for flash checks (QA, dev builds only): the runner action `incident-marker-frames`
  (`--simulate-monitoring-scope --qa-scenario <incident-marker-frames|path.json> --qa-output <dir>`;
  keys `skin`, `size`, `appearance`, `tier`, `timeline` (`loop`, `join`, `entry`, `escalation`), each
  `all` by default, `fps` 10–120 (30), `scale`, `layers` `composite|marker|both`) plays fixed timelines
  through the driver and the live install path (`IncidentMarkerLayerView.play`, the tree rebuilt on a
  tier change), freezes layer time and renders the presentation tree at k / fps. There is no screen
  capture and no permission prompt, and it is refused under the production bundle ID. Timelines: the
  ambient loop (`--loop` seam, each helmet frame held); a new incident's burst into two loops at three
  helmet phases; the static → ambient entry; and an off-grid escalation: minor → major, then
  major → critical mid-burst, a drop to major and a re-escalation. `step-NN-<label>-frames.json` lists
  each case's frames, fps, panel points, pixels per point and the art origin. The frames are **sampled**
  Core Animation, not the frames the desktop delivered, which are not measured. A test checks them
  against the CoreGraphics model at the same instants. The exporter stops if a presentation layer is unavailable.
  `scripts/incident-marker-frames.py --work <dir> --binary <isolated.app/Contents/MacOS/GitHubPet>`
  requires the app’s stamped source revision to match the checkout and records its executable SHA-256.
  It exports every case and runs flash-check.swift (@082a488, area, on composites) and
  `scripts/incident-marker-flash-cells.swift` (≤ 2/s per 8 pt cell, on marker-only frames, on the
  design grid and on every cell placement).
- Demo incident rows are shown but disabled ("No status page"); they open nothing.

### Settings
Settings are stored as one JSON blob in `UserDefaults` (`GitHubPet.settings.v1`). Missing or invalid
fields fall back to defaults, and values outside their range are clamped. They survive relaunch.

- Mascot visibility, size (64–256 pt), and position (saved after each drag; reset in Settings;
  ignored if mostly off-screen). An accepted position is moved just enough that the whole panel,
  including its count/quality badge, is on the display's visible area; near a screen edge this
  takes precedence over keeping the ground point fixed when resizing. A drop saves that settled
  position, so what is saved is what is shown.
- **Hidden for the beta (#94, #95, #107):** privacy mode, snooze and quiet hours stay in the code but
  `FeatureFlags` (in `GitHubPetCore/SettingsPresentation.swift`) hides every entry point: the Inbox
  Show/Hide details, Snooze menu and Snoozed/Quiet hours lines, and the Settings Alerts pane (whose
  review filter moves to the GitHub pane). While a feature is hidden its effective value is off
  (`PetSettings.effectivePrivacyMode`, `isSnoozed`, `quietHoursActive`, `alertsAllowed` take a
  `FeatureSet`), whatever an earlier build stored; stored preferences are never rewritten. Flip a
  switch to `true` to bring a feature back; tests run both states through `AppModel.Runtime.features`.
  The descriptions below are the behaviour with a feature shown.
- **Privacy mode** is **on by default**. It hides repository names and titles in the inbox, the
  menu-bar popover, the hover summary and accessibility labels, showing generic labels such as
  "Review request". Counts and data quality are still shown, and links behave the same. The inbox
  header has a **Show details** link that reveals names and titles in the inbox rows for the
  current app session only (never saved); hover, mascot and menu-bar text stay generic. Turning
  privacy mode on again hides the details immediately.
- **Reduce motion** (also on when macOS Reduce Motion is on) gives a static pose with no clips.
  Colour, symbol and text still change.
- **Snooze** (1 h, 4 h, until 9:00 tomorrow) and **quiet hours** (local time; can wrap past midnight;
  start = end means off) keep the mascot and menu-bar icon calm. The inbox keeps updating, and
  auth/critical states still show as text.
- Data source (Settings → GitHub → Source): GitHub CLI (default for new installs) or Fixtures. Saved settings keep their stored choice.

### Accessibility
The mascot panel is a single VoiceOver button labelled with the status and the privacy-aware
summary; its press action opens the Inbox, the same as a click.

### Windows and pointer
- Inbox and Settings windows always open at least as large as their content, even if an older,
  smaller frame was autosaved.
- Panel geometry follows the near-touch badge spacing (#28, docs/design/notifications/
  compact-badge-spacing.md at ef98a48; `MascotLayout`): art S×S centred at the bottom of a panel
  W = max(S, 96, labels) wide. DEMO is fixed at the leading inset; the count is left-aligned in a
  slot reserved for "99+". The slot sits at the trailing inset, or further left for a narrow skin
  (#116): a one-digit count's centre stays within a quarter of its height of the head's right edge
  (the rightmost column within 24 canvas px of each upright pose's top, narrowest pose), never
  closer to DEMO than the minimum gap. Mona keeps the trailing-inset slot at every size; Little
  Chris's moves to 50/72/149 pt at 64/128/256. For each drawn pose the count moves down so its
  rounded capsule sits 1 pt (+0.75 pt raster reserve, +0.75 pt more for upright poses at 1×,
  where resampled art leaves faint fringe) from the art's actual top contour (nearest distance);
  with nothing under it, it stays at the top of its lane. Contours are precomputed per pose at
  pack load, and the count is placed in the same render pass as the pose. The art
  top L is the smallest whole point at which DEMO and the widest count clear every pose:
  64/128/256 pt → 96×81, 128×148, 256×270. Labels are never truncated; fills keep at least 4.5:1
  text contrast. Without a pack, the labels stay above the art square. render-check rasterises
  the real view at 1× and 2× for every pose and count text, for Mona and again for Little Chris,
  and requires no overlapping pixel and a 0.5–4 pt nearest gap. Its badge-fit lines measure the
  rasterised count against each skin's rasterised head (`badge fit <skin> @<size> <scale>x`). Resizing (including dragging the size slider)
  keeps the art's ground point fixed on screen; the new origin is saved on the next run-loop
  turn because `$settings` delivers before the new value is stored.
- The hover summary sits beside the character (#27): right by default, left when the right
  screen edge has no room; never above. It is sized to its content first, then anchored to an
  invisible click-through 1×1 window at the arrow tip (the tip can lie just outside the panel).
  Its window never overlaps any visible pixel of any frame of the current state (attention
  uses its upright frames until #29 adds the lean), stays below the tags and on
  screen; within that its height minimises the worst gap to any frame. If a small mascot sits so
  low that a tall summary can't be both on screen and below the tags, staying on screen wins.
  The arrow tip is kept within 12 pt of the static pose. Between the two sides, it prefers one
  that keeps the DEMO and count labels clear (judged by their own rects, not the band between
  them); if neither the full nor the compact summary can be placed clear, the app logs
  "hover summary has no clear placement" instead of falling back silently. Below 80 pt the hover is a compact
  two-line summary (Demo or count, plus the count's quality; details in the Inbox), and so is
  any size where the full summary can't meet these limits (e.g. 80 pt).
  render-check shows the real windows on screen for 11 cases (64/128/256, left edge, centre,
  right edge; idle, attention, and urgent with privacy off) and requires a worst window-boundary
  gap and an arrow-to-art distance of at most 12 pt, no overlap, tags clear and on screen; it
  also drives a real mascot window through resizes and slider sweeps. Each case writes `hover-<state>-<size>-<position>.png`
  combining art, popover and display edge; the popover is natively captured where the OS
  allows it without Screen Recording permission, otherwise drawn from its window bounds (the
  caption and report say which).
- On the mascot, a press that ends 3 pt or more from where it started is a drag (move and save
  position), even if no intermediate drag events arrived; otherwise it's a click (open Inbox).

### Links
Only `https://github.com/...` URLs are opened, with no userinfo and no port other than 443.
Anything else is blocked and the inbox shows "Link blocked".

## Fixtures and QA hooks

In Fixtures mode the inbox footer has a **Simulator** menu:

| Action | Expected result |
|---|---|
| Inject entitlement event | One new row with a unique ID. Fires exactly one event: attention mood, one hop clip, filled menu-bar icon. |
| Inject workflow failure (urgent) | One new critical row with a unique ID. Mood becomes urgent, with a red count badge and the concerned pose. |
| Replay current snapshot | No change, no event |
| Partial data (toggle) | While it's on, every poll is partial: "Partial data", badge `N+`, assigned-issue fixture missing, no events. It stays on across the 30-second fixture poll until you turn it off. |
| Mark data stale | "Stale · last updated …", rows dimmed |
| Simulate disconnect / Reconnect | "Error: simulated disconnect" with rows dimmed. Reconnecting replays nothing, even an entitlement injected while disconnected. |
| Reset baseline | Next snapshot re-seeds silently (inbox and service incidents) |
| GitHub service incident → Inject minor / major / critical | One new incident (Demo names "Actions degraded", "Git operations outage", "Major outage: github.com"); one event, minor = attention, major/critical = urgent; marker at that tier. |
| GitHub service incident → Escalate one level | Every open incident one tier up (minor → major → critical): one urgent event and burst per tier reached; nothing once critical. |
| GitHub service incident → De-escalate one level (silent) | One tier down; no event. Escalating back to a tier already reached is silent too. |
| GitHub service incident → Escalate all to major | Open incidents below major become major (one event each, first time only). |
| GitHub service incident → Resolve all incidents | Rows leave quietly; "No active GitHub incidents"; no marker. |
| GitHub service incident → Reopen last resolved (silent) | The last resolved incident returns under its old ID; no event, marker at its tier. |
| GitHub service incident → Inject scheduled maintenance (ignored) | Reported by the (simulated) Statuspage payload but filtered by the real decoder: no row, no count, no marker. |
| GitHub service incident → Status fetch fails / recovers | Service status only: "GitHub status unavailable: simulated status fetch failure", last-known incidents dimmed, no marker, never "no incidents". Recovery re-baselines silently. The inbox is unaffected. |
| GitHub service incident → Mark status stale | Service status only: "GitHub status is stale", no marker; the next poll recovers silently. |

Simulated polls go through the real `StatusPageDecoder` as a Statuspage JSON payload. The submenu lists
each open incident with its current tier.

Mark data stale and Simulate disconnect also apply to service incidents ("GitHub status is stale",
"GitHub status unavailable: simulated disconnect", last-known incidents dimmed); reconnecting replays nothing.

Launch arguments and environment variables:

| Hook | Effect |
|---|---|
| `--defaults-suite <name>` / `GITHUB_PET_DEFAULTS_SUITE` | Store settings in an isolated defaults domain |
| `--reset-settings` | Start from defaults |
| `--fixtures` / `--gh` | Force the data source for this launch |
| `--inject-event-after <seconds>` | Inject one fixture entitlement event after a delay |
| `--start-time <ISO8601>` / `GITHUB_PET_START_TIME` | App clock starts at this instant and runs in real time (snooze, quiet hours, staleness) |
| `--clock-offset <seconds>` / `GITHUB_PET_CLOCK_OFFSET` | Shift the app clock |
| `TZ=<zone>` | Time zone for quiet hours |
| `GITHUB_PET_GH_PATH=<path>` | Use this `gh` (point at a missing path or a fake script) |
| `--render-snapshots <dir>` | Run a fixture scenario (baseline, inject, replay, partial, stale, disconnect, reconnect, privacy), render the real Inbox window, hover summary and mascot offscreen to PNGs in light (`name.png`) and dark (`name-dark.png`) appearance, including loading, urgent and reduced-motion static states (and a missing-`gh` state when `GITHUB_PET_GH_PATH` is set), and write `report.txt` (state, badge, rows, accessibility labels, the mascot's button/press contract, a drag-versus-click probe on the real mascot container, window sizes including Settings). Then quit. Always uses Demo fixtures, default settings and a throwaway preferences suite, whatever other flags or saved settings say, so its output never contains live data and it never changes your preferences. The missing-`gh` step runs only if `GITHUB_PET_GH_PATH` names a path that doesn't exist. No screen-recording permission needed. |
| `GITHUB_PET_PACK_DIR=<dir>` | Load this mascot pack instead of the bundled one. If validation fails, the placeholder is used and Settings explains why. |
| `--placeholder` | Draw the native vector placeholder instead of the bundled pack |

Example:

```sh
open -n .build/app/GitHubPet.app --args --defaults-suite qa.run1 --reset-settings --fixtures \
  --start-time 2026-11-12T21:59:30-08:00
GITHUB_PET_GH_PATH=/nonexistent .build/app/GitHubPet.app/Contents/MacOS/GitHubPet --gh --defaults-suite qa.nogh
```

## Mascot pack (schema v1)

Agreed with design: `<pack>/manifest.json` contains `schemaVersion: 1`, `id`, `name`,
`canvas {256, 256}`, `anchor [128, 232]` (bottom-centre ground point) and `states.{idle,attention,urgent}`.
Each state has `frames[]`, `durationMs[]` (125–2000 ms, one per frame, 1–12 frames), `loop` and
`staticFallback`. There's also an optional `frameSha256 {path: hex}`. Paths must be relative `.png`
files inside the pack (no `..`, and no symlinks that escape the pack). Every PNG must be exactly
256×256 and decodable by ImageIO with an alpha channel. The manifest is capped at 256 KB and each
image at 4 MB, and both limits are enforced before decoding or hashing. The mascot panel is the art square plus a fixed 22 pt lane above it for the DEMO and count tags, so adornments never cover the artwork and the panel doesn't change size between states. The art is continuous-tone, so the whole canvas is scaled smoothly and uniformly into the
square mascot panel, which keeps the anchor fixed. Reduced motion uses `staticFallback`.

The default pack is the designer's `assets/mascots/mona-pet-v1` (see `docs/design/`).
`scripts/build-app.sh` copies only its `manifest.json` and `frames/` into
`GitHubPet.app/Contents/Resources/MascotPacks/mona-pet-v1`. Under `swift run`, the app finds the
repository copy above `.build`. At launch the pack is validated (including SHA-256), and one line
goes to stderr: `GitHubPet: mascot pack mona-pet-v1 loaded from …`, or
`mascot placeholder (…reason…)`. If the pack is missing or invalid, the app still launches with
the placeholder.

## Known limitations (M1)
- The app is ad-hoc signed only, so it isn't notarized. For a downloaded copy, follow the
  [first-launch approval steps](install.md#4-first-launch-approve-the-app-once), including
  **Open Anyway** in System Settings on macOS 15 or later. Clean-Mac quarantined first launch
  remains unverified.
- The live `gh` source covers review requests and assigned issues. Entitlement data and
  configurable entitlement repositories exist only in fixtures for now.
- The event baseline lives in memory. A relaunch re-baselines silently, which is safe but means
  events that arrive while the app is closed are never announced.
- There's no UI test automation yet. GUI behaviour is verified by hand using the hooks above.
