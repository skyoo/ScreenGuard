import Foundation

enum DingTalkRetryPolicy {
    static func delay(for attempt: Int) -> TimeInterval {
        min(5 * pow(2, Double(max(0, attempt - 1))), 300)
    }
}
