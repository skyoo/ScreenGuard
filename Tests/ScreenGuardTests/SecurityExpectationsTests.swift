import Foundation
import Testing
@testable import ScreenGuard

struct SecurityExpectationsTests {
    @Test func launchdExplicitOverridesTakePrecedenceAndUnreadableIsUnknown() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["Label": "com.openssh.sshd", "Disabled": true], format: .xml, options: 0)
        let parsed = SecuritySettingsReader.parseServices(.init(output: "disabled services = {\n \"com.openssh.sshd\" => enabled\n}", exitCode: 0))
        #expect(SecuritySettingsReader.service("com.openssh.sshd", overrides: parsed, defaultsData: data) == .enabled)
        #expect(SecuritySettingsReader.service("com.openssh.sshd", overrides: [:], defaultsData: data) == .disabled)
        #expect(SecuritySettingsReader.service("com.openssh.sshd", overrides: nil, defaultsData: data) == .unknown)
        #expect(SecuritySettingsReader.service("other", overrides: [:], defaultsData: data) == .unknown)
        #expect(SecuritySettingsReader.parseServices(.init(output: "permission denied", exitCode: 0)) == nil)
        #expect(SecuritySettingsReader.parseServices(.init(output: "disabled services = {\n \"com.openssh.sshd\" => enabled\n", exitCode: 0)) == nil)
        #expect(SecuritySettingsReader.parseServices(.init(output: "disabled services = {\n \"com.openssh.sshd\" => enabled\n}", exitCode: 1)) == nil)
    }

    @Test func passwordSettingsNeverInventDefaultsOrAcceptInvalidDelay() {
        let unknown = SecuritySettingsReader.passwordObservations(required: nil, delay: nil)
        #expect(unknown.allSatisfy { $0.value == .unknown })
        let valid = SecuritySettingsReader.passwordObservations(required: true, delay: 0)
        #expect(valid[0].value == .enabled && valid[1].value == .seconds(0))
        for value: Any in [-1, 0.5, true, "0", Double.infinity, 2_147_483_648 as Int64] {
            #expect(SecuritySettingsReader.passwordObservations(required: "yes", delay: value).allSatisfy { $0.value == .unknown })
        }
    }

    @Test func explicitSSHExpectationCanAcceptEnabledAndUnknownNeverBecomesCompliant() {
        var preferences = SecurityExpectationPreferences()
        let ssh = SecuritySettingObservation(setting: .remoteLogin, value: .enabled)
        #expect(preferences.comparison(ssh) == .ignored)
        preferences.rules[SecuritySetting.remoteLogin.rawValue] = .enabled
        #expect(preferences.comparison(ssh) == .matches)
        #expect(preferences.comparison(.init(setting: .remoteLogin, value: .unknown)) == .unknown)
        preferences.rules[SecuritySetting.remoteLogin.rawValue] = .disabled
        #expect(preferences.comparison(ssh) == .deviates)
        #expect(preferences.comparison(.init(setting: .passwordDelay, value: .seconds(0))) == .matches)
        #expect(preferences.comparison(.init(setting: .passwordDelay, value: .seconds(2_147_483_647))) == .deviates)
    }

    @Test func baselineOnlyReportsChangesAndPreservesKnownValueAcrossUnknownAndRestart() throws {
        var baseline = SecuritySettingsBaseline()
        #expect(baseline.apply(.init(setting: .remoteLogin, value: .enabled)) == nil)
        #expect(baseline.apply(.init(setting: .remoteLogin, value: .unknown))?.kind == .securityCoverageGap)
        #expect(baseline.apply(.init(setting: .remoteLogin, value: .unknown)) == nil)
        var restored = try JSONDecoder().decode(SecuritySettingsBaseline.self, from: JSONEncoder().encode(baseline))
        #expect(restored.apply(.init(setting: .remoteLogin, value: .disabled))?.kind == .securityConfigurationChanged)
        #expect(restored.apply(.init(setting: .remoteLogin, value: .disabled)) == nil)
    }

    @MainActor @Test func expectationsAndObservedChangesPersistWithoutModifyingTheSystem() throws {
        let suite = "ScreenGuardExpectations.\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        monitor.updateExpectations { $0.rules[SecuritySetting.remoteLogin.rawValue] = .enabled }
        monitor.apply(.init(date: Date(), protections: nil, sessions: [], listeners: [], settings: [.init(setting: .remoteLogin, value: .enabled)]))
        monitor.apply(.init(date: Date(), protections: nil, sessions: [], listeners: [], settings: [.init(setting: .remoteLogin, value: .disabled)]))
        #expect(log.events.filter { $0.kind == .securityConfigurationChanged }.count == 1)
        #expect(monitor.pendingCount == 1)
        let restored = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        #expect(restored.expectations.mode(for: .remoteLogin) == .enabled)
        restored.apply(.init(date: Date(), protections: nil, sessions: [], listeners: [], settings: [.init(setting: .remoteLogin, value: .disabled)]))
        #expect(log.events.filter { $0.kind == .securityConfigurationChanged }.count == 1)
    }
}
