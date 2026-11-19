import Foundation
import Testing
@testable import ScreenGuard

@MainActor
struct DisplaySleepProtectionRulesTests {
    @Test func upgradeUsesForegroundDefaultsAndPreservesExplicitChangesAndEmptyList() throws {
        let suite = "ScreenGuard.DisplaySleep.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rules = DisplaySleepProtectionRules(defaults: defaults)
        #expect(rules.applications.allSatisfy { !$0.allowBackground && $0.valid })
        #expect(!rules.applications.contains { $0.bundleID == "com.tencent.xinWeChat" })
        rules.setBackground(true, for: "com.colliderli.iina")
        #expect(rules.add(bundleID: "com.colliderli.iina", name: "Duplicate"))
        let reloaded = DisplaySleepProtectionRules(defaults: defaults)
        #expect(reloaded.applications == rules.applications)
        #expect(reloaded.applications.first { $0.bundleID == "com.colliderli.iina" }?.allowBackground == true)
        for rule in reloaded.applications { reloaded.remove(rule.bundleID) }
        #expect(DisplaySleepProtectionRules(defaults: defaults).applications.isEmpty)
    }

    @Test func corruptRulesArePreservedWithoutEnablingAnyApplication() throws {
        let suite = "ScreenGuard.DisplaySleep.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let corrupt = Data("not-json".utf8)
        defaults.set(corrupt, forKey: DisplaySleepProtectionRules.key)
        let rules = DisplaySleepProtectionRules(defaults: defaults)
        #expect(rules.applications.isEmpty && rules.loadError != nil)
        #expect(defaults.data(forKey: DisplaySleepProtectionRules.key) == corrupt)
        #expect(rules.add(bundleID: "org.videolan.vlc", name: "VLC"))
        #expect(rules.loadError == nil)
    }

    @Test func namesIDsAndRuleCountAreBounded() throws {
        let suite = "ScreenGuard.DisplaySleep.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("[]".utf8), forKey: DisplaySleepProtectionRules.key)
        let rules = DisplaySleepProtectionRules(defaults: defaults)
        #expect(!rules.add(bundleID: "bad id", name: "Player"))
        #expect(!rules.add(bundleID: "com.test.player", name: "Player\nInjected"))
        for index in 0..<64 { #expect(rules.add(bundleID: "com.test.player\(index)", name: "Player \(index)")) }
        #expect(!rules.add(bundleID: "com.test.extra", name: "Extra"))
    }
}
