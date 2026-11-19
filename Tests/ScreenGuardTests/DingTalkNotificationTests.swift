import Foundation
import Testing
@testable import ScreenGuard

struct DingTalkNotificationTests {
    @Test func parsesSecurityEventsAndUTF8Chunks() throws {
        let parser = DingTalkHelperOutputParser()
        let line = Data("EVENT\tdenied\tread_only\t账号***\n".utf8)
        let split = line.count - 5
        #expect(parser.append(Data(line.prefix(split))).isEmpty)
        let parsed = try #require(parser.append(Data(line.suffix(line.count - split))).first)
        #expect(DingTalkHelperEvent.parse(parsed) ==
            .audit(.securityDenied, "只读模式禁止控制操作", "账号***"))
    }

    @Test func oldConfigurationDefaultsToControlEnabled() throws {
        let old = #"{"enabled":true,"client_id":"test","allowed_staff_ids":["staff-a"]}"#
        let config = try JSONDecoder().decode(DingTalkConfigFile.self, from: Data(old.utf8))
        #expect(!config.readOnly)
        let protected = DingTalkConfigFile(enabled: true, clientID: "test", allowedStaffIDs: ["a"], readOnly: true)
        let reloaded = try JSONDecoder().decode(DingTalkConfigFile.self, from: JSONEncoder().encode(protected))
        #expect(reloaded.readOnly)
    }
    @Test func stateNotificationUsesMessagePayload() {
        let event = DingTalkNotification.Event.status("状态变化：显示器已熄屏")
        #expect(event.argument == "status")
        #expect(event.messageText == "状态变化：显示器已熄屏")
        #expect(event.title == "状态通知")
    }

    @Test func securityNotificationsUseTheirOwnHelperEventAndResultLabel() {
        let event = DingTalkNotification.Event.security("SSH 认证失败")
        #expect(event.argument == "security")
        #expect(event.messageText == "SSH 认证失败")
        #expect(event.title == "安全通知")
    }

    @Test func helperLifecycleNotificationsUseDistinctEvents() {
        #expect(DingTalkNotification.Event.helperStopped.argument == "helper-stopped")
        #expect(DingTalkNotification.Event.helperRecovered.argument == "helper-recovered")
    }

    @Test func helperOutputParserHandlesPartialLinesAndMetadataOnlyEvents() {
        let parser = DingTalkHelperOutputParser()
        #expect(parser.append(Data("RE".utf8)).isEmpty)
        #expect(parser.append(Data("ADY\nEVENT\treceived\tmessage-1\nEVENT\treply_failed\twebhook timeout\n".utf8))
            == ["READY", "EVENT\treceived\tmessage-1", "EVENT\treply_failed\twebhook timeout"])
        #expect(DingTalkHelperEvent.parse("EVENT\treceived\tmessage-1") == .received)
        #expect(DingTalkHelperEvent.parse("EVENT\treplied\tmessage-1") == .replied)
        #expect(DingTalkHelperEvent.parse("EVENT\treply_failed\twebhook timeout") == .replyFailed("webhook timeout"))
    }
}
