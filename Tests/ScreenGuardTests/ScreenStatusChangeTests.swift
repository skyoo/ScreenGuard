import Foundation
import Testing
@testable import ScreenGuard

struct ScreenStatusChangeTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func lockAndUnlockUseSpecificTitlesAndObservedDuration() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start)
        #expect(tracker.message(policy: "自动监控中") == nil)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(10))
        let lockedMessage = tracker.message(policy: "空闲 5 分钟后锁屏")
        let locked = try #require(lockedMessage)
        #expect(locked.hasPrefix("🔒 已锁屏 · 屏幕仍亮着"))
        #expect(!locked.contains("活跃"))
        #expect(!locked.contains("自动控制"))
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(23))
        let unlockedMessage = tracker.message(policy: "自动监控中")
        let unlocked = try #require(unlockedMessage)
        #expect(unlocked.hasPrefix("🔓 已解锁 · 本次锁屏约 13 秒"))
        #expect(tracker.message(policy: "自动监控中") == nil)
    }

    @Test func startupLockedAndUnknownGapsNeverInventLockDurations() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start)
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(20))
        let unlockedMessage = tracker.message(policy: "开启")
        let unlocked = try #require(unlockedMessage)
        #expect(unlocked.hasPrefix("🔓 已解锁"))
        #expect(!unlocked.contains("本次锁屏"))
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(30))
        _ = tracker.message(policy: "开启")
        tracker.observe(.init(display: .unknown, lock: .unknown), sessionActive: true, at: start.addingTimeInterval(40))
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(50))
        #expect(tracker.message(policy: "开启")?.contains("本次锁屏") == false)
    }

    @Test func wakeDoesNotImplyUnlockAndManualSnapshotRetainsPolicy() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: true, at: start)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(5))
        let wakeMessage = tracker.message(policy: "开启", now: start.addingTimeInterval(35))
        let wake = try #require(wakeMessage)
        #expect(wake.hasPrefix("🖥 屏幕已亮起 · 仍处于锁屏"))
        #expect(!wake.contains("已解锁"))
        let snapshotMessage = tracker.message(policy: "自动监控已暂停", current: true, now: start.addingTimeInterval(8))
        let snapshot = try #require(snapshotMessage)
        #expect(snapshot.hasPrefix("🖥 当前屏幕状态"))
        #expect(snapshot.contains("当前用户会话：已切入"))
        #expect(snapshot.contains("自动控制：自动监控已暂停"))
    }

    @Test func quickLockUnlockCycleIsOneMessageRatherThanLostDuringDebounce() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(1))
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(2))
        #expect(tracker.message(policy: "开启")?.hasPrefix("🔓 已解锁 · 本次锁屏约 1 秒") == true)
        #expect(tracker.message(policy: "开启") == nil)
    }

    @Test func wakeAndUnlockNineteenSecondsLaterProduceExactlyOneCombinedMessage() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start)
        tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: true, at: start.addingTimeInterval(10))
        _ = tracker.message(policy: "开启", now: start.addingTimeInterval(12))
        let wake = start.addingTimeInterval(5_391)
        let unlock = wake.addingTimeInterval(19)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: wake)
        #expect(tracker.notificationDelay(now: wake.addingTimeInterval(2)) == 28)
        #expect(tracker.message(policy: "开启", now: wake.addingTimeInterval(2)) == nil)
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: unlock)
        #expect(tracker.notificationDelay(now: unlock) == 0)
        let combined = tracker.message(policy: "开启", now: unlock.addingTimeInterval(2))
        let text = try #require(combined)
        #expect(text.hasPrefix("🔓 屏幕亮起并已解锁 · 本次锁屏约 1 小时 30 分"))
        #expect(text.contains("亮屏时间：\(NotificationText.timestamp(wake))"))
        #expect(text.contains("状态时间：\(NotificationText.timestamp(unlock))"))
        #expect(text.contains("亮屏后约 19 秒解锁"))
        #expect(!text.contains("仍处于锁屏"))
        #expect(tracker.message(policy: "开启", now: wake.addingTimeInterval(30)) == nil)
    }

    @Test func wakeDeadlineIsFixedAndStillLockedAtThirtySecondsSendsReminder() throws {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: false, at: start)
        let wake = start.addingTimeInterval(5)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: false, at: wake)
        #expect(tracker.message(policy: "开启", now: wake.addingTimeInterval(2)) == nil)
        // Session transitions and repeated polls cannot restart the 30-second timer.
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: wake.addingTimeInterval(20))
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: wake.addingTimeInterval(25))
        #expect(tracker.notificationDelay(now: wake.addingTimeInterval(25)) == 5)
        #expect(tracker.message(policy: "开启", now: wake.addingTimeInterval(29)) == nil)
        let reminder = tracker.message(policy: "开启", now: wake.addingTimeInterval(30))
        #expect(reminder?.hasPrefix("🖥 屏幕已亮起 · 仍处于锁屏") == true)
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: wake.addingTimeInterval(40))
        let unlock = tracker.message(policy: "开启", now: wake.addingTimeInterval(42))
        #expect(unlock?.hasPrefix("🔓 已解锁") == true)
        #expect(unlock?.contains("亮屏时间") == false)
    }

    @Test func unlockAtWindowBoundaryMergesEvenWhenDebounceFinishesLater() {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: true, at: start)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(1))
        tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(31))
        let message = tracker.message(policy: "开启", now: start.addingTimeInterval(33))
        #expect(message?.hasPrefix("🔓 屏幕亮起并已解锁") == true)
        #expect(message?.contains("亮屏后约 30 秒解锁") == true)
        #expect(message?.contains("本次锁屏") == false)
    }

    @Test func sleepingAgainOrUnknownStateCancelsPendingMerge() {
        for interrupted in [SystemState(display: .asleep, lock: .locked), SystemState(display: .unknown, lock: .unknown)] {
            var tracker = ScreenStatusChangeTracker()
            tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: true, at: start)
            tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(1))
            tracker.observe(interrupted, sessionActive: true, at: start.addingTimeInterval(5))
            #expect(tracker.notificationDelay(now: start.addingTimeInterval(5)) == 0)
            tracker.observe(.init(display: .awake, lock: .unlocked), sessionActive: true, at: start.addingTimeInterval(10))
            let message = tracker.message(policy: "开启", now: start.addingTimeInterval(12))
            #expect(message?.contains("亮屏时间") == false)
        }
    }

    @Test func manualSnapshotBypassesWakeDelayAndDoesNotSendDuplicateWakeLater() {
        var tracker = ScreenStatusChangeTracker()
        tracker.observe(.init(display: .asleep, lock: .locked), sessionActive: true, at: start)
        tracker.observe(.init(display: .awake, lock: .locked), sessionActive: true, at: start.addingTimeInterval(1))
        let snapshot = tracker.message(policy: "开启", current: true, now: start.addingTimeInterval(2))
        #expect(snapshot?.hasPrefix("🖥 当前屏幕状态") == true)
        #expect(tracker.notificationDelay(now: start.addingTimeInterval(2)) == 0)
        #expect(tracker.message(policy: "开启", now: start.addingTimeInterval(31)) == nil)
    }
}
