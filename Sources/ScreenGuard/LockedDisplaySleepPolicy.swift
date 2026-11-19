import Foundation

/// A separate deadline for a locked, lit display. HID activity and playback do
/// not extend it; a real display wake or unlock starts a new observation window.
struct LockedDisplaySleepPolicy {
    private var litSince: Date?
    private var lastAttempt: Date?

    mutating func reset() { litSince = nil; lastAttempt = nil }

    mutating func shouldSleep(now: Date, monitoring: Bool, sessionActive: Bool,
                              lock: LockState, display: DisplayState, minutes: Int) -> Bool {
        guard monitoring, sessionActive, lock == .locked,
              display == .awake || display == .partiallyAsleep else { reset(); return false }
        if litSince == nil || now < litSince! { litSince = now; lastAttempt = nil }
        let interval = Double(min(30, max(1, minutes))) * 60
        guard let since = litSince, now.timeIntervalSince(since) >= interval else { return false }
        guard lastAttempt.map({ now.timeIntervalSince($0) >= 30 }) ?? true else { return false }
        lastAttempt = now
        return true
    }
}
