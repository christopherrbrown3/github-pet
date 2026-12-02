import Foundation
import Testing
@testable import GitHubPet

/// #138: the dev-only hooks (`--replay-clips`, `--dump-incident-frames`) are dropped under the
/// production bundle ID, so the shipping app never replays clips, writes frame dumps, or swaps to
/// fixtures and an in-memory preferences domain because of them.
@Suite struct DevHookGuardTests {
    static let arguments = ["GitHubPet", "--replay-clips", "5", "--dump-incident-frames", "/tmp/github-pet-dump"]
    static let markerArguments = ["GitHubPet", "--incident-fixture", "critical", "--incident-escalate-after", "25",
                                  "--marker-ready-after", "25", "--hide-mascot", "--app-reduce-motion"]

    @Test func productionBundleIgnoresDevHooks() {
        let options = LaunchOptions.parse(arguments: Self.arguments, environment: [:],
                                          bundleIdentifier: LaunchOptions.productionBundleID)
        #expect(options.replayClipsEvery == nil)
        #expect(options.dumpIncidentFrames == nil)
        #expect(options.forcedSource == nil, "the dump's fixtures switch must not apply either")
        #expect(options.defaultsSuite == nil)
        #expect(!options.resetSettings)
    }

    @Test func otherBundlesKeepDevHooks() {
        for id in [LaunchOptions.productionBundleID + ".qa", "dev.github-pet.GitHubPetX", nil] as [String?] {
            let options = LaunchOptions.parse(arguments: Self.arguments, environment: [:], bundleIdentifier: id)
            #expect(options.replayClipsEvery == 5, "\(id ?? "nil")")
            #expect(options.dumpIncidentFrames?.path == "/tmp/github-pet-dump", "\(id ?? "nil")")
            #expect(options.forcedSource == "fixtures")
            #expect(options.defaultsSuite == LaunchOptions.dumpDefaultsSuite)
        }
    }

    /// #179: the CPU measurement hooks are dev-only too.
    @Test func productionBundleIgnoresMarkerMeasurementHooks() {
        let options = LaunchOptions.parse(arguments: Self.markerArguments, environment: [:],
                                          bundleIdentifier: LaunchOptions.productionBundleID)
        #expect(options.incidentFixture == nil && options.incidentEscalateAfter == nil && options.markerReadyAfter == nil)
        #expect(!options.hideMascot && !options.appReduceMotion && options.forcedSource == nil)
        let dev = LaunchOptions.parse(arguments: Self.markerArguments, environment: [:],
                                      bundleIdentifier: LaunchOptions.productionBundleID + ".cpu179")
        #expect(dev.incidentFixture == "critical" && dev.incidentEscalateAfter == 25 && dev.markerReadyAfter == 25)
        #expect(dev.hideMascot && dev.appReduceMotion && dev.forcedSource == "fixtures")
        #expect(LaunchOptions.parse(arguments: ["GitHubPet", "--incident-fixture", "bogus"], environment: [:],
                                    bundleIdentifier: nil).incidentFixture == nil)
    }
}
