import Foundation
import IOKit.pwr_mgt
import Testing
@testable import ScreenGuard

struct IdleDisplaySleepGuardTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let active = DisplaySleepRequest.active(applications: ["IINA"])
    private let held = IdleDisplaySleepGuard.State.held(applications: ["IINA"])
    private let rule = DisplaySleepApplicationRule(bundleID: "com.colliderli.iina", name: "IINA")
    private func sample(_ request: DisplaySleepRequest, at seconds: Double = 0) -> DisplaySleepRequestSample {
        .init(date: start.addingTimeInterval(seconds), request: request)
    }
    private func assertion(_ type: String = kIOPMAssertPreventUserIdleDisplaySleep, level: Any = 255) -> [String: Any] {
        [kIOPMAssertionTypeKey as String: type as String, kIOPMAssertionLevelKey as String: level]
    }

    @Test func parsesOwningProcessesWithoutTreatingAudioDownloadsOrUserActivityAsPlayback() {
        let parsed = DisplaySleepRequestReader.parse([
            1: [assertion(level: 1), assertion()], 2: [assertion(level: 0)],
            3: [assertion(kIOPMAssertPreventUserIdleSystemSleep)],
            4: [[kIOPMAssertionTypeKey as String: "UserIsActive"]],
            5: [assertion(kIOPMAssertionTypeNoDisplaySleep)]
        ])
        #expect(parsed == [1, 5])
        #expect(DisplaySleepRequestReader.parse([:]) == [])
    }

    @Test func malformedAssertionDataIsUnknownRatherThanAFalsePlaybackSignal() {
        #expect(DisplaySleepRequestReader.parse(nil) == nil)
        #expect(DisplaySleepRequestReader.parse([1: "invalid"]) == nil)
        #expect(DisplaySleepRequestReader.parse([-1: [assertion()]]) == nil)
        #expect(DisplaySleepRequestReader.parse([1: [[:]]]) == nil)
        for level: Any in ["1", true, 0.5, -1, 2] {
            #expect(DisplaySleepRequestReader.parse([1: [assertion(level: level)]]) == nil)
        }
    }

    @Test func weChatNeverHoldsDisplayThroughAnUnrelatedGlobalOrForegroundRequest() {
        let snapshot = DisplaySleepRequestSnapshot(date: start, processIDs: [11731])
        for front in ["com.tencent.xinWeChat", rule.bundleID, "com.apple.finder"] {
            let selected = DisplaySleepRequestSelector.select(snapshot, rules: [rule], foregroundBundleID: front, now: start) { _ in "com.tencent.xinWeChat" }
            #expect(selected.request == .clear)
        }
        let failed = DisplaySleepRequestSnapshot(date: .distantPast, processIDs: nil)
        #expect(DisplaySleepRequestSelector.select(failed, rules: [rule], foregroundBundleID: nil, now: start) { _ in nil }.request == .clear)
    }

    @Test func protectionRequiresAnActualRequestAndForegroundOrExplicitBackgroundPermission() {
        let snapshot = DisplaySleepRequestSnapshot(date: start, processIDs: [9])
        func selected(_ rules: [DisplaySleepApplicationRule], front: String?, requests: DisplaySleepRequestSnapshot = snapshot) -> DisplaySleepRequest {
            DisplaySleepRequestSelector.select(requests, rules: rules, foregroundBundleID: front, now: start) { _ in rule.bundleID }.request
        }
        #expect(selected([rule], front: rule.bundleID) == active)
        #expect(selected([rule], front: "com.apple.finder") == .clear)
        #expect(selected([rule], front: rule.bundleID, requests: .init(date: start, processIDs: [])) == .clear)
        var background = rule; background.allowBackground = true
        #expect(selected([background], front: "com.apple.finder") == active)
        #expect(selected([], front: rule.bundleID) == .clear)
        #expect(selected([rule], front: rule.bundleID, requests: .init(date: start, processIDs: nil)) == .unknown)
    }

    @Test func helpersMatchTheirEnclosingApplicationWithoutBundlePrefixGuessing() {
        let outer = URL(fileURLWithPath: "/tmp/ScreenGuardFixture/Browser.app").resolvingSymlinksInPath()
        let helper = outer.appendingPathComponent("Contents/Frameworks/Browser Helper.app")
        let allowed: Set<String> = ["com.example.browser"]
        #expect(DisplaySleepRequestSelector.containingApplication(at: helper, allowed: allowed) {
            $0.path == outer.path ? "com.example.browser" : "com.example.browser.helper"
        } == "com.example.browser")
        #expect(DisplaySleepRequestSelector.containingApplication(at: helper, allowed: allowed) { _ in "com.example.browser.unrelated" } == nil)
    }

    @Test func twoHourPlaybackAndReleaseWaitFullThresholdWithAppNameInStatus() {
        var guardState = IdleDisplaySleepGuard()
        for seconds in stride(from: 0.0, through: 7200.0, by: 5) {
            let state = guardState.observe(sample(active, at: seconds), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(seconds))
            #expect(state == held && !state.allowsAutomaticAction)
            #expect(state.description.contains("IINA"))
        }
        let deadline = start.addingTimeInterval(7505)
        #expect(guardState.observe(sample(.clear, at: 7205), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(7205)) == .grace(until: deadline))
        #expect(!guardState.observe(sample(.clear, at: 7504), enabled: true, idleMinutes: 5, now: deadline.addingTimeInterval(-1)).allowsAutomaticAction)
        #expect(guardState.observe(sample(.clear, at: 7505), enabled: true, idleMinutes: 5, now: deadline).allowsAutomaticAction)
    }

    @Test func resumedRequestRestartsGraceAndThresholdChangesApplyDuringGrace() {
        var guardState = IdleDisplaySleepGuard()
        _ = guardState.observe(sample(active), enabled: true, idleMinutes: 5, now: start)
        _ = guardState.observe(sample(.clear, at: 5), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(5))
        #expect(guardState.observe(sample(active, at: 60), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(60)) == held)
        #expect(guardState.observe(sample(.clear, at: 65), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(65)) == .grace(until: start.addingTimeInterval(365)))
        #expect(guardState.observe(sample(.clear, at: 125), enabled: true, idleMinutes: 1, now: start.addingTimeInterval(125)) == .clear)
    }

    @Test func lockedOrInactiveSessionBypassesActiveRequestsUnknownAndReleaseGrace() {
        for request in [active, .unknown, .clear] {
            var guardState = IdleDisplaySleepGuard()
            _ = guardState.observe(sample(active), enabled: true, idleMinutes: 5, now: start)
            _ = guardState.observe(sample(.clear, at: 5), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(5))
            let state = guardState.observe(sample(request, at: 10), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(10), sessionUnlocked: false)
            #expect(state == .sessionInactive && state.allowsAutomaticAction)
            #expect(guardState.observe(sample(.clear, at: 15), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(15)) == .clear)
        }
    }

    @Test func failedStaleOrFutureReadsCanOnlyHoldForThirtySeconds() {
        for first in [sample(.unknown), sample(active, at: -11), sample(active, at: 1)] {
            var guardState = IdleDisplaySleepGuard()
            _ = guardState.observe(sample(active), enabled: true, idleMinutes: 5, now: start)
            #expect(guardState.observe(first, enabled: true, idleMinutes: 5, now: start) == .unknown)
            #expect(guardState.observe(sample(.unknown, at: 29), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(29)) == .unknown)
            for seconds in [30.0, 600.0] {
                let state = guardState.observe(sample(.unknown, at: seconds), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(seconds))
                #expect(state == .unavailable && state.allowsAutomaticAction)
            }
            #expect(guardState.observe(sample(.clear, at: 605), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(605)) == .clear)
        }
    }

    @Test func transientReadErrorsDoNotRenewReleaseGrace() {
        var guardState = IdleDisplaySleepGuard()
        _ = guardState.observe(sample(active), enabled: true, idleMinutes: 5, now: start)
        _ = guardState.observe(sample(.clear, at: 5), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(5))
        _ = guardState.observe(sample(.unknown, at: 10), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(10))
        #expect(guardState.observe(sample(.clear, at: 15), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(15)) == .grace(until: start.addingTimeInterval(305)))
    }

    @Test func optOutAndClearStartupKeepHIDPolicyAndClockRollbackRestartsGrace() {
        var guardState = IdleDisplaySleepGuard()
        #expect(guardState.observe(sample(.clear), enabled: true, idleMinutes: 5, now: start) == .clear)
        #expect(guardState.observe(sample(active), enabled: false, idleMinutes: 5, now: start) == .disabled)
        _ = guardState.observe(sample(active, at: 10), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(10))
        _ = guardState.observe(sample(.clear, at: 15), enabled: true, idleMinutes: 5, now: start.addingTimeInterval(15))
        #expect(guardState.observe(sample(.clear), enabled: true, idleMinutes: 5, now: start) == .grace(until: start.addingTimeInterval(300)))
    }
}
