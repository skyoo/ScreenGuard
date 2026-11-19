import Testing
@testable import ScreenGuard

struct DingTalkRetryPolicyTests {
    @Test func retryDelayGrowsAndIsCapped() {
        #expect(DingTalkRetryPolicy.delay(for: 1) == 5)
        #expect(DingTalkRetryPolicy.delay(for: 2) == 10)
        #expect(DingTalkRetryPolicy.delay(for: 3) == 20)
        #expect(DingTalkRetryPolicy.delay(for: 8) == 300)
    }
}
