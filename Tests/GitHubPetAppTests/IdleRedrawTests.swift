import AppKit
import Combine
import Foundation
import Testing
@testable import GitHubPetCore
@testable import GitHubPet

/// #166: a visible idle mascot redraws only when its art changes, and the 0.25 s tick no longer
/// tells every view about the clock. Gestures keep their 30 fps and in-between motion its 8 fps.
@Suite(.serialized) @MainActor struct IdleRedrawTests {
    private static let start = Date(timeIntervalSince1970: 1_763_208_000) // a whole minute
    private static let mona = [2000, 200, 200, 2000]
    private static let idle = IdleFrameSchedule(mood: .idle, clockOffset: 0, durationsMs: mona)

    private func redraw(pack: Bool = true, clip: EventClipQueue.Clip? = nil, stage: ClipStage = .empty,
                        dozeHasClip: Bool = false) -> MascotView.Redraw {
        MascotView.redraw(pack: pack, clip: clip, stage: stage, dozeHasClip: dozeHasClip,
                          now: Self.start, idle: Self.idle)
    }

    @Test func idlePackRedrawsOnFrameChangesOnly() {
        #expect(redraw() == .idleFrames(Self.idle))
        // A doze without a doze clip shows the idle loop.
        #expect(redraw(stage: ClipStage(dozeStart: Self.start)) == .idleFrames(Self.idle))
    }

    @Test func gesturesAndInBetweenMotionKeepTheirRates() {
        let event = InboxEvent(item: FixtureSimulator().injectEntitlementEvent())
        let gesture = MascotView.Redraw.continuous(fps: 30), motion = MascotView.Redraw.continuous(fps: 8)
        #expect(redraw(clip: EventClipQueue.Clip(event: event, startedAt: Self.start)) == gesture)
        #expect(redraw(stage: ClipStage(dragStart: Self.start)) == gesture)
        #expect(redraw(pack: false) == motion, "the placeholder breathes")
        #expect(redraw(stage: ClipStage(dozeStart: Self.start), dozeHasClip: true) == motion, "doze's Z effects move")
        #expect(redraw(stage: ClipStage(released: (Self.start.addingTimeInterval(-0.05), 4))) == motion, "release spring")
        #expect(redraw(stage: ClipStage(released: (Self.start.addingTimeInterval(-1), 4))) == .idleFrames(Self.idle),
                "a settled spring holds")
    }

    /// #138: a pack with frame-sequence clips (~70 ms frames) still idles on frame changes and draws
    /// its clips at 60 fps; held poses and other packs keep 30.
    @Test func fastClipsIdleOnFrameChangesAndPlayAt60() {
        func fast(clip: EventClipQueue.Clip? = nil, stage: ClipStage = .empty) -> MascotView.Redraw {
            MascotView.redraw(pack: true, clip: clip, stage: stage, dozeHasClip: false,
                              now: Self.start, idle: Self.idle, fastClips: true)
        }
        #expect(fast() == .idleFrames(Self.idle))
        let event = InboxEvent(item: FixtureSimulator().injectEntitlementEvent())
        #expect(fast(clip: EventClipQueue.Clip(event: event, startedAt: Self.start)) == .continuous(fps: 60))
        #expect(fast(stage: ClipStage(dragStart: Self.start)) == .continuous(fps: 30), "drag shows frames")
    }

    /// The memo must key on everything the width depends on: the same text at another size or role
    /// is a different width (QA #168).
    @Test func countWidthMemoKeysOnSizeAndRole() {
        let small = Tag.textWidth("42", role: .count, size: 11), large = Tag.textWidth("42", role: .count, size: 22)
        #expect(large > small * 1.8 && large < small * 2.2, "\(small) at 11 pt, \(large) at 22 pt")
        #expect(Tag.textWidth("42", role: .count, size: 11) == small, "memoized")
        #expect(Tag.textWidth("DEMO", role: .demo, size: 11) != Tag.textWidth("DEMO", role: .count, size: 11))
    }

    /// The schedule SwiftUI reads: never faster than the pose changes, on the app clock.
    @Test(arguments: [0.0, 86_400.37])
    func scheduleEntriesAreFrameChanges(offset: TimeInterval) {
        let schedule = IdleFrameSchedule(mood: .idle, clockOffset: offset, durationsMs: Self.mona)
        func pose(_ date: Date) -> MascotPose {
            MascotAnimator.pose(mood: .idle, clip: nil, now: date.addingTimeInterval(offset), reducedMotion: false,
                                idleEpoch: .distantPast) { _ in Self.mona }
        }
        let entries = Array(schedule.entries(from: Self.start.addingTimeInterval(0.3), mode: .normal).prefix(20))
        #expect(entries.count == 20)
        for (previous, next) in zip(entries, entries.dropFirst()) {
            #expect(next.timeIntervalSince(previous) >= Double(FrameClock.minimumDurationMs) / 1000 - 0.001)
            #expect(pose(next) != pose(previous))
        }
        // 20 entries span about 4.4 s loops of 4 frames: about 22 s, not 20 frames at 8 fps.
        #expect(entries.last!.timeIntervalSince(entries.first!) > 15)
        let held = IdleFrameSchedule(mood: .attention, clockOffset: offset, durationsMs: Self.mona)
        #expect(Array(held.entries(from: Self.start, mode: .normal).prefix(3)).count == 1, "a held mood draws once")
    }

    @Test(arguments: [false, true])
    func idleTicksDoNotNotifyViews(reducedMotion: Bool) async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_763_208_001) }
        let clock = Clock()
        var options = LaunchOptions.parse(arguments: ["GitHubPet", "--fixtures"], environment: [:])
        options.userDefaultsOverride = EphemeralDefaults(name: "dev.github-pet.tests.idle-redraw.\(UUID().uuidString)")
        _ = NSApplication.shared
        let app = AppModel(options: options, runtime: AppModel.Runtime(now: { clock.now }, systemReducedMotion: { reducedMotion },
                                                                      schedulesTimers: false))
        app.tick()
        await Task.yield()
        var notified = 0
        let observer = app.objectWillChange.sink { _ in notified += 1 }
        defer { observer.cancel() }
        // Within one minute and with nothing else changing, ticks only advance the clock.
        for _ in 0..<160 {
            clock.now += 0.25
            app.tick()
        }
        #expect(notified == 0)
        #expect(app.now == clock.now, "readers still get the latest tick")
        clock.now = Self.start.addingTimeInterval(60)
        app.tick()
        #expect(notified == 1, "a new minute reaches views (quiet hours)")
    }

    /// A snooze that ends mid-minute reaches views on the tick it ends, not at the next minute.
    @Test func snoozeEndingMidMinuteNotifiesViews() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_763_208_001) }
        let clock = Clock()
        var options = LaunchOptions.parse(arguments: ["GitHubPet", "--fixtures"], environment: [:])
        options.userDefaultsOverride = EphemeralDefaults(name: "dev.github-pet.tests.idle-redraw.\(UUID().uuidString)")
        _ = NSApplication.shared
        let app = AppModel(options: options, runtime: AppModel.Runtime(now: { clock.now }, systemReducedMotion: { false },
                                                                      schedulesTimers: false, features: .allOn))
        app.settings.snoozeUntil = Self.start.addingTimeInterval(30.1)
        app.tick()
        await Task.yield()
        var notified: [Date] = []
        let observer = app.objectWillChange.sink { _ in notified.append(clock.now) }
        defer { observer.cancel() }
        for _ in 0..<160 {
            clock.now += 0.25
            app.tick()
        }
        #expect(notified == [Self.start.addingTimeInterval(30.25)], "once, on the first tick after the snooze ends")
    }

    /// #179: the incident marker plays in Core Animation. Its burst, the handoff to ambient and the
    /// ambient loop never notify SwiftUI views: ticks through a whole burst and into ambient publish nothing.
    @Test func incidentMarkerNeverNotifiesViewsOnTicks() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_763_208_001) }
        let clock = Clock()
        var options = LaunchOptions.parse(arguments: ["GitHubPet", "--fixtures"], environment: [:])
        options.userDefaultsOverride = EphemeralDefaults(name: "dev.github-pet.tests.idle-redraw.\(UUID().uuidString)")
        _ = NSApplication.shared
        let app = AppModel(options: options, runtime: AppModel.Runtime(now: { clock.now }, systemReducedMotion: { false },
                                                                      schedulesTimers: false))
        app.tick()
        app.injectServiceIncident(.critical)
        #expect(app.markerBurst != nil, "a new incident bursts while the marker may animate")
        app.tick()
        await Task.yield()
        var notified = 0
        let observer = app.objectWillChange.sink { _ in notified += 1 }
        defer { observer.cancel() }
        for _ in 0..<40 {   // 10 s: the 6 s burst, the handoff and ambient
            clock.now += 0.25
            app.tick()
        }
        #expect(app.markerBurst == nil)
        if case .ambient = app.markerMotion(at: clock.now) {} else { Issue.record("expected ambient after the burst") }
        #expect(notified == 0, "the marker never drives the SwiftUI scene")
    }

    /// #179 review: the marker's phase, burst and playback run on the monotonic marker clock. A wall-clock
    /// correction (NTP, a manual change) neither replays a finished burst nor re-phases ambient, while
    /// fixed-date renders and a runtime without a marker clock stay on the app clock.
    @Test func wallClockCorrectionsNeverReplayOrRephaseTheMarker() async {
        final class Clock: @unchecked Sendable {
            var now = Date(timeIntervalSince1970: 1_763_208_001)
            var host: TimeInterval = 500
        }
        let clock = Clock()
        var options = LaunchOptions.parse(arguments: ["GitHubPet", "--fixtures"], environment: [:])
        options.userDefaultsOverride = EphemeralDefaults(name: "dev.github-pet.tests.idle-redraw.\(UUID().uuidString)")
        _ = NSApplication.shared
        var runtime = AppModel.Runtime(now: { clock.now }, systemReducedMotion: { false }, schedulesTimers: false)
        runtime.markerClock = { clock.host }
        let app = AppModel(options: options, runtime: runtime)
        #expect(app.markerClock() == app.clock(), "the marker clock reads the app clock at launch")
        app.tick()
        app.injectServiceIncident(.critical)
        let start = app.markerClock()
        #expect(app.markerBurst != nil)
        func advance(_ seconds: TimeInterval, wall jump: TimeInterval = 0) {
            clock.host += seconds
            clock.now += seconds + jump
            app.tick()
        }
        advance(2, wall: -60)   // the wall clock is set back a minute mid-burst
        #expect(abs((app.markerDriver.burstAge(at: app.markerClock()) ?? -1) - 1.9) < 1e-6, "the burst runs on, not pending again")
        advance(1, wall: 20)    // and forward: the burst neither ends early nor skips ahead
        #expect(abs((app.markerDriver.burstAge(at: app.markerClock()) ?? -1) - 2.9) < 1e-6)
        advance(4)
        #expect(app.markerBurst == nil)
        advance(1, wall: -120)
        #expect(app.markerBurst == nil, "setting the clock back never replays a finished burst")
        #expect(abs((app.markerDriver.u(at: app.markerClock()) ?? 0) - 8) < 1e-6, "u counts monotonic seconds")
        // A fixed app-clock date maps onto the marker clock: now is u = 8, a second ago u = 7.
        if case .ambient(let u, _)? = app.markerMotion(at: app.clock().addingTimeInterval(-1)) { #expect(abs(u - 7) < 1e-6) }
        else { Issue.record("expected ambient") }
        #expect(app.markerClock().timeIntervalSince(start) == 8)

        let fixed = AppModel(options: options, runtime: AppModel.Runtime(now: { clock.now }, schedulesTimers: false))
        clock.now += 30
        #expect(fixed.markerClock() == fixed.clock(), "no marker clock: renders and tests stay on the app clock")
    }
}
