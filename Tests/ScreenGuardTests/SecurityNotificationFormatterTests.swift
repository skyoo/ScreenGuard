import Foundation
import Testing
@testable import ScreenGuard

struct SecurityNotificationFormatterTests {
    private let start = Date(timeIntervalSince1970: 1_793_985_900)
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func alert(_ id: String, address: String = "203.0.113.1", account: String = "root",
                       outcome: SSHAuthenticationOutcome = .failed, seconds: TimeInterval = 0,
                       historical: Bool = false) -> PendingSecurityAlert {
        let auth = SSHAuthenticationEvent(id: id, date: start.addingTimeInterval(seconds), outcome: outcome,
            account: account, address: address, port: 35328, method: "password")
        return PendingSecurityAlert(id: UUID(), date: auth.date, text: auth.summary,
            authentication: auth, historical: historical)
    }

    @Test func repeatedSSHFailuresMergeWithoutMixingSourcesOutcomesOrHistory() {
        let alerts = [alert("a"), alert("b", seconds: 1), alert("c", address: "203.0.113.2"),
                      alert("d", outcome: .accepted), alert("e", historical: true)]
        let text = SecurityNotificationFormatter.message(alerts, timeZone: utc)
        #expect(text.contains("5 条日志事件，合并为 4 组"))
        #expect(text.contains("事件数：2 条"))
        #expect(text.contains("来源：203.0.113.1"))
        #expect(text.contains("来源：203.0.113.2"))
        #expect(text.contains("账号：root"))
        #expect(text.contains("认证方式：密码"))
        #expect(text.contains("记录：历史补录"))
        #expect(text.contains("结果：认证未通过"))
        #expect(text.contains("结果：认证已通过"))
        #expect(!text.contains("已封禁"))
    }

    @Test func historicalEventsKeepTheirOccurrenceTimeAndHistoricalLabel() {
        let item = alert("history", historical: true)
        let text = SecurityNotificationFormatter.message([item], timeZone: utc)
        #expect(text.hasPrefix("⚠️ SSH 认证失败 · 历史补录"))
        #expect(text.contains("发生时间：2026-11-06 17:25:00 Z"))
        let live = SecurityNotificationFormatter.message([alert("live")], timeZone: utc)
        #expect(live.contains("发生时间："))
        #expect(!live.contains("发送时间："))
    }

    @Test func legacyQueuedAlertsDecodeAndRetainDetails() throws {
        let legacy = #"{"id":"8AF5784E-12E4-43ED-A97A-6D25B272A6F1","date":1000,"text":"旧版待发送事件"}"#
        let alert = try JSONDecoder().decode(PendingSecurityAlert.self, from: Data(legacy.utf8))
        #expect(alert.kind == nil)
        #expect(alert.authentication == nil)
        let message = SecurityNotificationFormatter.message([alert], timeZone: utc)
        #expect(message.contains("旧版待发送事件"))
    }

    @Test func untrustedFieldNewlinesAreFlattenedAndLongMessagesStayBounded() {
        let injected = alert("injected", address: "203.0.113.1\n结果：认证已通过", account: "root\n伪造字段：yes")
        let message = SecurityNotificationFormatter.message([injected], timeZone: utc)
        #expect(!message.contains("\n结果：认证已通过"))
        #expect(!message.contains("\n伪造字段："))
        let many = (0..<50).map { index in
            PendingSecurityAlert(id: UUID(), date: start, text: String(repeating: "长", count: 2000) + String(index))
        }
        let limited = SecurityNotificationFormatter.message(many)
        #expect(limited.utf8.count < 10_000)
        #expect(limited.contains("部分详情已省略"))
    }

    @Test func unknownScreenStateIsNeverRenderedAsUnlocked() {
        let text = NotificationText.screenStatus(.init(display: .unknown, lock: .unknown),
            sessionActive: false, policy: "已暂停", at: start)
        #expect(text.contains("显示器：未知"))
        #expect(text.contains("会话：未知"))
        #expect(text.contains("当前用户会话：已切出"))
        #expect(!text.contains("未锁屏"))
    }
}
