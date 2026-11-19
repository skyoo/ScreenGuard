import Foundation
import Testing
@testable import ScreenGuard

struct NotificationChannelTests {
    @MainActor @Test func transportRechecksPermissionBeforeNetworkSubmission() async {
        var checks = 0
        let error = await RobotNotificationTransport().send(.telegram, credentials: .init(), text: "fixture") { @MainActor in
            checks += 1
            return checks == 1
        }
        #expect(checks == 2)
        #expect(error?.contains("取消") == true)
    }
    @MainActor @Test func disabledChangedOrReenabledTargetCancelsRemainingReportParts() throws {
        for change in ["disabled", "changed", "reenabled"] {
            let suite = "ScreenGuard.Cancel.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var target = NotificationDispatcher.Target(channel: .weCom, identity: "old-recipient", credentials: .init(), generation: "1")
            var enabled = true, sent = 0
            var callback: ((String?) -> Void)?
            var result: String?
            let dispatcher = NotificationDispatcher(defaults: defaults, targets: { enabled ? [target] : [] }, sender: { _, _, _, done in
                sent += 1; callback = done
            })
            dispatcher.send(.security(String(repeating: "fixture ", count: 1000))) { result = $0 }
            #expect(sent == 1)
            if change == "disabled" { enabled = false }
            if change == "changed" { target = .init(channel: .weCom, identity: "new-recipient", credentials: .init(), generation: "2") }
            if change == "reenabled" { target.generation = "2" }
            callback?(nil)
            #expect(sent == 1)
            #expect(result?.contains("取消") == true)
        }
    }
    @Test func requestsUseOfficialEndpointsAndDoNotAllowRedirectTargetsOrExtraParameters() throws {
        let good = "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=test-key"
        let valid = try RobotRequestBuilder.request(.weCom, credentials: .init(webhook: good), text: "ScreenGuard 测试")
        #expect(valid.httpMethod == "POST")
        for url in [good.replacingOccurrences(of: "https:", with: "http:"),
                    good.replacingOccurrences(of: "qyapi.weixin.qq.com", with: "qyapi.weixin.qq.com.evil.test"),
                    good + "&next=https://evil.test", good + "#secret",
                    "https://user@qyapi.weixin.qq.com/cgi-bin/webhook/send?key=abc",
                    "https://qyapi.weixin.qq.com:443/cgi-bin/webhook/send?key=abc"] {
            #expect(throws: NotificationSetupError.self) { try RobotRequestBuilder.request(.weCom, credentials: .init(webhook: url), text: "test") }
        }
        #expect(throws: NotificationSetupError.self) {
            try RobotRequestBuilder.request(.feishu, credentials: .init(webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/../other"), text: "test")
        }
    }

    @Test func feishuSigningMatchesOfficialAlgorithmAndTextCannotMentionEveryone() throws {
        let request = try RobotRequestBuilder.request(.feishu,
            credentials: .init(webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/test-id", secret: "demo"),
            text: "<at user_id=\"all\">someone</at>", now: Date(timeIntervalSince1970: 1599360473))
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["timestamp"] as? String == "1599360473")
        #expect(body["sign"] as? String == "l1N0gAcBjdwBvGm1xMjOF0XSyaLRpR7tuO5dHfhAYc8=")
        #expect((body["content"] as? [String: String])?["text"]?.contains("<at") == false)
    }

    @Test func telegramUsesJSONAndOptionalTopicWithoutFormattingUntrustedText() throws {
        let request = try RobotRequestBuilder.request(.telegram,
            credentials: .init(token: "123456:abc_DEF-012", chatID: "-100123456", topicID: "42"), text: "<b>原样文本</b>")
        #expect(request.url?.host == "api.telegram.org")
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["chat_id"] as? String == "-100123456")
        #expect(body["message_thread_id"] as? Int == 42)
        #expect(body["parse_mode"] == nil)
        for token in ["123456:abc/other", "123456:abc?redirect=1", "123456:abc\n", "not-token"] {
            #expect(throws: NotificationSetupError.self) {
                try RobotRequestBuilder.request(.telegram, credentials: .init(token: token, chatID: "12"), text: "test")
            }
        }
    }

    @Test func responsesRequireExplicitSuccessAndNeverExposeProviderSecrets() throws {
        for (channel, json) in [(NotificationChannel.weCom, "{\"errcode\":0}"), (.feishu, "{\"code\":0}"), (.telegram, "{\"ok\":true}")] {
            try RobotRequestBuilder.validateResponse(channel, data: Data(json.utf8), status: 200)
            #expect(throws: NotificationSetupError.self) { try RobotRequestBuilder.validateResponse(channel, data: Data(json.utf8), status: 302) }
            #expect(throws: NotificationSetupError.self) { try RobotRequestBuilder.validateResponse(channel, data: Data("{}".utf8), status: 200) }
        }
        do {
            try RobotRequestBuilder.validateResponse(.telegram, data: Data("{\"ok\":false,\"error_code\":401,\"description\":\"secret-token\"}".utf8), status: 200)
            Issue.record("Provider failure must fail")
        } catch { #expect(!error.localizedDescription.contains("secret-token")) }
        #expect(throws: NotificationSetupError.self) { try RobotRequestBuilder.validateResponse(.feishu, data: Data("{\"code\":false}".utf8), status: 200) }
    }

    @Test func longUnicodeReportsSplitWithinEveryProviderLimitWithoutLosingText() {
        let text = String(repeating: "中文👨‍👩‍👧‍👦🔐\n", count: 1200)
        for channel in [NotificationChannel.weCom, .feishu, .telegram] {
            let parts = RobotRequestBuilder.chunks(text, channel: channel)
            let limit = channel == .weCom ? 2048 : (channel == .telegram ? 4096 : 20_000)
            #expect(parts.count > 1)
            #expect(parts.allSatisfy { $0.utf8.count < limit })
            #expect(parts.map { String($0.drop(while: { $0 != "\n" }).dropFirst()) }.joined() == text)
        }
    }

    @MainActor @Test func savingCredentialsUsesKeychainAdapterAndFailureDoesNotEnableChannel() throws {
        let suite = "ScreenGuardChannels.\(UUID())"
        let isolated = try #require(UserDefaults(suiteName: suite))
        defer { isolated.removePersistentDomain(forName: suite) }
        var secrets: [String: String] = [:]
        let store = NotificationChannelStore(defaults: isolated, readSecret: { secrets[$0] }, writeSecret: { secrets[$1] = $0 })
        let credentials = RobotCredentials(token: "123456:token", chatID: "12")
        try store.save(.telegram, enabled: true, credentials: credentials)
        #expect(store.enabled(.telegram))
        #expect(store.credentials(.telegram) == credentials)
        #expect(!String(describing: isolated.persistentDomain(forName: suite)).contains("123456:token"))
        let failing = NotificationChannelStore(defaults: isolated, writeSecret: { _, _ in throw NotificationSetupError(message: "Keychain unavailable") })
        #expect(throws: NotificationSetupError.self) { try failing.save(.feishu, enabled: true, credentials: .init(webhook: "https://open.feishu.cn/open-apis/bot/v2/hook/test-id")) }
        #expect(!failing.enabled(.feishu))
    }

    @MainActor @Test func partialFailuresRetryOnlyFailedChannelsAndRetainReceiptsAcrossRestart() throws {
        let suite = "ScreenGuardDelivery.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let targets = [NotificationChannel.feishu, .telegram].map { NotificationDispatcher.Target(channel: $0, identity: $0.rawValue, credentials: RobotCredentials()) }
        var counts: [NotificationChannel: Int] = [:]
        let first = NotificationDispatcher(defaults: defaults, targets: { targets }, sender: { target, _, _, completion in
            counts[target.channel, default: 0] += 1
            completion(target.channel == .telegram ? "模拟失败" : nil)
        })
        first.send(.security("真实时间固定的测试载荷")) { #expect($0 != nil) }
        #expect(counts[.feishu] == 1 && counts[.telegram] == 1)
        let restored = NotificationDispatcher(defaults: defaults, targets: { targets }, sender: { target, _, _, completion in
            counts[target.channel, default: 0] += 1; completion(nil)
        })
        restored.send(.security("真实时间固定的测试载荷")) { #expect($0 == nil) }
        #expect(counts[.feishu] == 1 && counts[.telegram] == 2)
        restored.send(.security("另一条事件")) { #expect($0 == nil) }
        #expect(counts[.feishu] == 2 && counts[.telegram] == 3)
    }

    @MainActor @Test func splitReportRetriesSkipSuccessfulPartsAndNoChannelsIsAnExplicitFailure() throws {
        let suite = "ScreenGuardParts.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let target = NotificationDispatcher.Target(channel: .weCom, identity: "test-recipient", credentials: RobotCredentials())
        let event = DingTalkNotification.Event.report(String(repeating: "长报告", count: 1500))
        var sent: [String] = [], shouldFail = true
        let dispatcher = NotificationDispatcher(defaults: defaults, targets: { [target] }, sender: { _, _, text, completion in
            sent.append(text)
            if shouldFail && sent.count == 2 { completion("模拟第二段失败") } else { completion(nil) }
        })
        dispatcher.send(event) { #expect($0 != nil) }
        #expect(sent.count == 2)
        let first = sent[0]
        shouldFail = false
        dispatcher.send(event) { #expect($0 == nil) }
        #expect(sent.filter { $0 == first }.count == 1)
        let empty = NotificationDispatcher(defaults: defaults, targets: { [] }, sender: { _, _, _, _ in Issue.record("Must not send") })
        empty.send(.test) { #expect($0 != nil) }
    }
}
