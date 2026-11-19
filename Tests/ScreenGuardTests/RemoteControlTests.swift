import Foundation
import Testing
@testable import ScreenGuard

struct RemoteControlTests {
    @Test func allowListsRequireStablePlatformUserIDsAndNeverAcceptEmptyLists() throws {
        #expect(try RemoteControlValidation.users("123\n456,123", channel: .telegram) == ["123", "456"])
        #expect(throws: NotificationSetupError.self) { try RemoteControlValidation.users("-100123", channel: .telegram) }
        #expect(throws: NotificationSetupError.self) { try RemoteControlValidation.users("@username", channel: .telegram) }
        #expect(throws: NotificationSetupError.self) { try RemoteControlValidation.users(" ", channel: .weCom) }
        #expect(throws: NotificationSetupError.self) { try RemoteControlValidation.users("some_user", channel: .feishu) }
        #expect(try RemoteControlValidation.users("ou_user_a", channel: .feishu) == ["ou_user_a"])
    }
    @MainActor @Test func receivingAndPushAreIndependentAndSecretsStayOutOfPreferences() throws {
        let suite = "ScreenGuardRemote.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var secrets: [String: String] = [:], changed: [NotificationChannel] = []
        let store = RemoteControlStore(defaults: defaults, readSecret: { secrets[$0] }, writeSecret: { secrets[$1] = $0 })
        store.onChange = { changed.append($0) }
        #expect(!store.configuration(.telegram).enabled)
        #expect(store.configuration(.telegram).readOnly)
        let credentials = RemoteControlCredentials(token: "123456:fake_test_token_for_unit_tests")
        try store.save(.telegram, enabled: true, readOnly: true, users: "123", credentials: credentials)
        #expect(store.configuration(.telegram).enabled)
        #expect(store.credentials(.telegram) == credentials)
        #expect(defaults.object(forKey: NotificationChannel.telegram.enabledKey) == nil)
        let saved = try #require(defaults.data(forKey: "screenGuard.remote.telegram.v1"))
        #expect(!String(decoding: saved, as: UTF8.self).contains(credentials.token))
        store.disable(.telegram)
        #expect(!store.configuration(.telegram).enabled)
        #expect(store.credentials(.telegram) == credentials)
        #expect(changed == [.telegram, .telegram])
    }
    @MainActor @Test func keychainFailureDoesNotEnableReceivingOrStartHelpers() throws {
        let suite = "ScreenGuardRemoteFailure.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RemoteControlStore(defaults: defaults, readSecret: { _ in nil }, writeSecret: { _, _ in throw NotificationSetupError(message: "test failure") })
        var changes = 0; store.onChange = { _ in changes += 1 }
        #expect(throws: NotificationSetupError.self) {
            try store.save(.feishu, enabled: true, readOnly: true, users: "ou_test", credentials: .init(appID: "cli_test", secret: "test-secret"))
        }
        #expect(!store.configuration(.feishu).enabled)
        #expect(changes == 0)
    }
}
