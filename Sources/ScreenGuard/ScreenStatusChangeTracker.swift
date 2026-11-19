import Foundation

struct ScreenStatusSnapshot: Equatable {
    let display: DisplayState
    let lock: LockState
    let sessionActive: Bool

    init(_ state: SystemState, sessionActive: Bool) {
        display = state.display
        lock = state.lock
        self.sessionActive = sessionActive
    }
}

struct ScreenStatusChangeTracker {
    static let wakeMergeInterval: TimeInterval = 30
    private var observed: ScreenStatusSnapshot?
    private var notified: ScreenStatusSnapshot?
    private var changedAt: Date?
    private var lockedAt: Date?
    private var lockDuration: TimeInterval?
    private var pendingUnlock = false
    private var pendingWakeAt: Date?
    private var mergedWakeAt: Date?
    private var unlockedAt: Date?

    mutating func observe(_ state: SystemState, sessionActive: Bool, at date: Date = Date()) {
        let next = ScreenStatusSnapshot(state, sessionActive: sessionActive)
        guard let previous = observed else {
            observed = next
            notified = next
            changedAt = date
            return
        }
        if next.lock == .unknown {
            lockedAt = nil
            lockDuration = nil
            pendingWakeAt = nil
            mergedWakeAt = nil
        }
        if previous.lock != next.lock {
            if previous.lock == .unlocked && next.lock == .locked {
                lockedAt = date
                lockDuration = nil
                pendingUnlock = false
                pendingWakeAt = nil
                mergedWakeAt = nil
                unlockedAt = nil
            } else if previous.lock == .locked && next.lock == .unlocked {
                lockDuration = lockedAt.flatMap { date >= $0 ? date.timeIntervalSince($0) : nil }
                lockedAt = nil
                pendingUnlock = true
                unlockedAt = date
                mergedWakeAt = pendingWakeAt.flatMap { wake in
                    (0...Self.wakeMergeInterval).contains(date.timeIntervalSince(wake)) ? wake : nil
                }
                pendingWakeAt = nil
            } else {
                lockedAt = nil
                lockDuration = nil
                pendingUnlock = false
                pendingWakeAt = nil
                mergedWakeAt = nil
                unlockedAt = nil
            }
        }
        if next.display == .unknown || next.display == .asleep {
            pendingWakeAt = nil
            mergedWakeAt = nil
        } else if previous.lock == .locked && next.lock == .locked &&
                    ((previous.display == .asleep && next.display != .asleep) ||
                     (previous.display == .partiallyAsleep && next.display == .awake)) {
            // Keep the first wake's deadline; session events and repeated samples
            // must not extend the merge window indefinitely.
            if pendingWakeAt == nil { pendingWakeAt = date }
        }
        if previous != next { changedAt = date }
        observed = next
    }

    var notificationCategory: NotificationCategory { pendingUnlock ? .unlock : .screen }
    var eventDate: Date { (pendingUnlock ? unlockedAt : nil) ?? changedAt ?? Date() }

    func notificationDelay(now: Date = Date()) -> TimeInterval {
        guard let wake = pendingWakeAt else { return 0 }
        return max(0, min(Self.wakeMergeInterval, wake.addingTimeInterval(Self.wakeMergeInterval).timeIntervalSince(now)))
    }

    mutating func message(policy: String, current: Bool = false, now: Date = Date()) -> String? {
        guard current || notificationDelay(now: now) == 0 else { return nil }
        guard let observed, current || observed != notified || pendingUnlock else { return nil }
        let previous = pendingUnlock && notified?.lock == .unlocked
            ? ScreenStatusSnapshot(.init(display: observed.display, lock: .locked), sessionActive: observed.sessionActive)
            : notified
        let text = NotificationText.screenStatus(.init(display: observed.display, lock: observed.lock),
            sessionActive: observed.sessionActive, policy: policy, current: current,
            at: current ? now : ((pendingUnlock ? unlockedAt : nil) ?? changedAt ?? now),
            previous: previous, lockDuration: lockDuration, wakeAt: current ? nil : mergedWakeAt)
        notified = observed
        pendingUnlock = false
        pendingWakeAt = nil
        mergedWakeAt = nil
        return text
    }
}
