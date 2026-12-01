# Persistent incident motion constraints

Reviewed Beta 8 at `8ef95809affbcb626f2a88646b3b7a9b2ccb2545`. This is a source review. No app launch, defaults domains, CPU measurements or runtime acceptance results.

## What drives a frame

`ServiceStatusMonitor.apply` supplies comparable events to `AppModel.applyServiceStatus`. A new incident or tier rise can set one burst start time. Baseline, recovery and unchanged polls produce no burst. `IncidentMarker.current` selects the lead from fresh confirmed active incidents. Loading, stale, failed and resolved states remove the marker. The model refreshes freshness on tick and applies `IncidentMarker.retained` when synchronizing, discarding the old burst when the marker disappears. Keep the status and inbox available independently of panel visibility.

`AppModel.effectiveReducedMotion` combines system and app preferences with OR. Event intake checks that value and feature-aware alert permission. At draw time `markerPhase` checks permission again. Quiet hours and enabled snooze select the static marker. Production disables snooze via FeatureFlags, including stored legacy values. The system observer, gesture cancellation and tick paths clear playback when suppression begins. `IncidentMarker.phase` bounds motion to six seconds, fades newly introduced layers and settles in the final 600 ms. A steady loop needs its own eligibility decision so event suppression, freshness and the static fallback continue to apply after the burst.

`MascotView.body` renders one scene at a supplied QA date or under effective Reduce Motion. Otherwise its shared schedule selects 30 fps for a burst or gesture, up to 60 for fast clips, 8 for placeholder motion, doze or spring, and frame deadlines for pack idle (including helmet idle). Held moods can have no further idle frames. A loop driven only by that idle schedule can freeze. Treating every incident as bursting forces whole-scene updates for its lifetime. A private repeating Canvas clock would bypass fixed-date renders and the parent’s static path unless explicitly gated.

`MascotWindow.update` orders the panel out while retaining its hosting view. Clip enqueue checks mascot visibility, but burst creation checks motion and alert permission only. The redraw selector takes neither panel visibility nor occlusion. Framework throttling and actual hidden CPU are unverified. Gate new marker scheduling on displayed, unoccluded presentation and cancel pending wakeups on transitions. Recompute from current source on return.

## What protects the labels

`IncidentMarkerView` draws sweep, smoke, flames and siren behind the rotating figure. Its upright Canvas clips all layers to `IncidentMarker.frame(in:)` before scaling from 256 design units. The full panel width allows side gutters. The upper edge respects both y=64 and the reserved tag band plus layout gap. Keep new effects inside this clip, including blur/glow after compositing. The JSON specifies a 2 pt label margin. Core tests check slot geometry, layout, small-size overrides and Swift spec equality with JSON.

The design preview measures unclipped per-tier art at 64, 128 and 256 over static plus 180 burst frames. The native SnapshotRenderer probe unions label masks across pack state frames and fallback poses using 99+, then unions each tier’s static and 0, 0.7, 1.9, 3.1, 5.3 and 5.7 s marker masks. At all three sizes and 1×/2× it measures overlap, nearest gap, top-band pixels and gutter usage. Sparse native burst samples miss persistent-loop extrema and wraparound.

## Flash assessment

The existing flame edges move at 0.42 and 0.61 s periods and the beacon sweeps every 1.2 s. A moving bright edge can repeatedly change a pixel’s luminance even at constant fill opacity. Neither nominal fps nor a single layer’s period bounds the combined flash count. For the approved look, target at most three general or red flashes in every sliding one-second interval, including burst-to-loop and loop seams. If relying on the area exception, measure simultaneous affected area at maximum size against the specified visual-field threshold. No rendered candidate was available for this assessment. [W3C guidance on SC 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html)

## Handoff checklist

- [ ] Design specifies steady and static frames per tier, clock cadence, loop seam and burst handoff. Compare the composite on light and dark backgrounds, including saturated red and the largest supported size.
- [ ] Developer adds clock-driven cases for baseline, reconnect, repeat poll, escalation and resolution. An eligible steady marker can resume without creating a new event or replaying a burst. Check expiry into stale while offline, failure and recovery.
- [ ] Developer exercises app-only and system-only Reduce Motion, quiet-hours boundaries and feature-enabled snooze mid-loop and mid-burst. Suppression immediately shows a meaningful still. Test legacy snooze with its feature disabled.
- [ ] Developer tests schedule selection for packed, placeholder and held poses, overlapping clips, hidden and fully occluded panels, and restore. Fixed-date renders remain deterministic. Verify no marker wakeups while suppressed or invisible.
- [ ] Extend preview and native mask checks through a complete loop, transitions and extrema for each tier and both skins. Require zero top-band pixels, zero label overlap and at least the specified margin.
- [ ] After Chris approves the look, QA runs the fixture workflows on the built candidate, checks recorded composite frames across seams for general and red flashes, and measures visible, hidden and occluded rendering against Stream A’s Beta 8 incident baseline and +25% budget. Report offscreen and live evidence separately.
