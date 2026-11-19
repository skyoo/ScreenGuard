import Foundation
import Testing
@testable import ScreenGuard

struct LockedDisplaySleepPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func lockedDisplaySleepsAtDeadlineRegardlessOfHIDOrPlayback() {
        var policy = LockedDisplaySleepPolicy()
        for seconds in stride(from: 0.0, to: 60, by: 5) {
            #expect(policy.shouldSleep(now: start.addingTimeInterval(seconds), monitoring: true, sessionActive: true,
                                      lock: .locked, display: .awake, minutes: 1) == false)
        }
        #expect(policy.shouldSleep(now: start.addingTimeInterval(60), monitoring: true, sessionActive: true,
                                  lock: .locked, display: .awake, minutes: 1) == true)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(65), monitoring: true, sessionActive: true,
                                   lock: .locked, display: .awake, minutes: 1) == false)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(90), monitoring: true, sessionActive: true,
                                  lock: .locked, display: .awake, minutes: 1) == true)
    }

    @Test func wakingLockedDisplayGetsFullUnlockWindowAndUnlockCancelsDeadline() {
        var policy = LockedDisplaySleepPolicy()
        _ = policy.shouldSleep(now: start, monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1)
        _ = policy.shouldSleep(now: start.addingTimeInterval(30), monitoring: true, sessionActive: true, lock: .locked, display: .asleep, minutes: 1)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(600), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == false)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(659), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == false)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(660), monitoring: true, sessionActive: true, lock: .locked, display: .partiallyAsleep, minutes: 1) == true)
        _ = policy.shouldSleep(now: start.addingTimeInterval(670), monitoring: true, sessionActive: true, lock: .unlocked, display: .awake, minutes: 1)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(1000), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == false)
    }

    @Test func pauseUnknownStateAndInactiveSessionCancelTimerWithoutInferringSleep() {
        for (monitoring, active, lock, display) in [(false, true, LockState.locked, DisplayState.awake),
            (true, false, .locked, .awake), (true, true, .unknown, .awake), (true, true, .locked, .unknown)] {
            var policy = LockedDisplaySleepPolicy()
            _ = policy.shouldSleep(now: start, monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1)
            #expect(policy.shouldSleep(now: start.addingTimeInterval(60), monitoring: monitoring, sessionActive: active, lock: lock, display: display, minutes: 1) == false)
            #expect(policy.shouldSleep(now: start.addingTimeInterval(600), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == false)
        }
    }

    @Test func changedDelayAndClockRollbackUseCurrentPolicy() {
        var policy = LockedDisplaySleepPolicy()
        _ = policy.shouldSleep(now: start, monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 5)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(60), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == true)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(-5), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == false)
        #expect(policy.shouldSleep(now: start.addingTimeInterval(55), monitoring: true, sessionActive: true, lock: .locked, display: .awake, minutes: 1) == true)
    }
}
