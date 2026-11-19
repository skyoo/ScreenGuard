import Darwin
import Foundation
import Testing
@testable import ScreenGuard

struct SecurityConfigurationTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ScreenGuardConfigTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func hashesDetectContentsAndPermissionsWithoutPersistingKeys() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("authorized_keys")
        func read() -> ConfigurationObservation {
            SecurityConfigurationReader.files(id: "keys", title: "授权密钥", area: .critical, paths: [path.path])
        }
        var baseline = SecurityConfigurationBaseline()
        #expect(baseline.apply(read()).isEmpty)
        try Data("ssh-ed25519 PRIVATE-TEST-CONTENT comment".utf8).write(to: path)
        #expect(baseline.apply(read()).first?.text.contains("新增") == true)
        try Data("ssh-ed25519 CHANGED-TEST-CONTENT comment".utf8).write(to: path)
        #expect(baseline.apply(read()).first?.text.contains("修改") == true)
        #expect(chmod(path.path, 0o600) == 0)
        _ = baseline.apply(read())
        #expect(chmod(path.path, 0o644) == 0)
        #expect(baseline.apply(read()).count == 1)
        let saved = try JSONEncoder().encode(baseline)
        #expect(!String(decoding: saved, as: UTF8.self).contains("TEST-CONTENT"))
        baseline = try JSONDecoder().decode(SecurityConfigurationBaseline.self, from: saved)
        #expect(baseline.apply(read()).isEmpty)
        try FileManager.default.removeItem(at: path)
        #expect(baseline.apply(read()).first?.text.contains("删除") == true)
        try Data().write(to: path)
        #expect(read().entries?.count == 1)
    }

    @Test func partialReadsPreserveBaselineAndRecoveryDoesNotInventDeletion() throws {
        var baseline = SecurityConfigurationBaseline()
        let entry = ConfigurationEntry(id: "/test/job.plist", fingerprint: "one", summary: "before")
        let good = ConfigurationObservation(id: "jobs", title: "自启动项", area: .startup, entries: [entry.id: entry])
        let failed = ConfigurationObservation(id: "jobs", title: "自启动项", area: .startup, entries: nil)
        #expect(baseline.apply(good).isEmpty)
        #expect(baseline.apply(failed).first?.kind == .securityCoverageGap)
        #expect(baseline.apply(failed).isEmpty)
        baseline = try JSONDecoder().decode(SecurityConfigurationBaseline.self, from: JSONEncoder().encode(baseline))
        #expect(baseline.apply(good).isEmpty)
        let changed = ConfigurationEntry(id: entry.id, fingerprint: "two", summary: "after")
        let change = baseline.apply(.init(id: "jobs", title: "自启动项", area: .startup, entries: [entry.id: changed]))
        #expect(change.first?.kind == .startupItemChanged)
        #expect(change.first?.text.contains("原：before") == true)
        #expect(change.first?.text.contains("现：after") == true)
    }

    @Test func startupInventoryParsesMetadataWithoutCopyingArgumentsOrFollowingLinks() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let job = root.appendingPathComponent("job.plist")
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "Label": "test.job", "ProgramArguments": ["/usr/bin/true", "SECRET-ARGUMENT"],
            "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false]
        ], format: .xml, options: 0)
        try data.write(to: job)
        let link = root.appendingPathComponent("linked.plist")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nonexistent/private-target")
        let observation = SecurityConfigurationReader.directory(id: "jobs", title: "自启动", area: .startup, path: root.path, suffix: ".plist")
        let entries = try #require(observation.entries)
        #expect(entries.count == 2)
        #expect(entries[job.path]?.program == "/usr/bin/true")
        #expect(entries[job.path]?.summary.contains("RunAtLoad=是") == true)
        #expect(entries[job.path]?.summary.contains("条件启动") == true)
        #expect(entries[link.path]?.program == nil)
        #expect(entries[link.path]?.summary.contains("目标未读取") == true)
        #expect(!String(decoding: try JSONEncoder().encode(entries), as: UTF8.self).contains("SECRET-ARGUMENT"))
        let directoryLink = root.appendingPathComponent("folder")
        try FileManager.default.createSymbolicLink(at: directoryLink, withDestinationURL: root)
        #expect(SecurityConfigurationReader.directory(id: "link", title: "link", area: .startup, path: directoryLink.path, suffix: ".plist").entries == nil)
    }

    @Test func specialAndOversizedFilesAreUnknownRatherThanBlockingOrReadingEverything() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let start = Date()
        #expect(SecurityConfigurationReader.files(id: "fifo", title: "fifo", area: .critical, paths: [fifo.path]).entries == nil)
        #expect(Date().timeIntervalSince(start) < 1)
        let large = root.appendingPathComponent("large")
        try Data(repeating: 1, count: 1_048_577).write(to: large)
        #expect(SecurityConfigurationReader.files(id: "large", title: "large", area: .critical, paths: [large.path]).entries == nil)
    }

    @Test func directoryGroupOrderIsStableAndErrorsStayUnknown() throws {
        func read(_ text: String, code: Int32? = 0) -> ConfigurationObservation {
            SecurityConfigurationReader.groupObservation("admin", title: "管理员", result: .init(output: text, exitCode: code))
        }
        var baseline = SecurityConfigurationBaseline()
        #expect(baseline.apply(read("GroupMembers: UUID2 UUID1\nGroupMembership: bob alice")).isEmpty)
        #expect(baseline.apply(read("GroupMembership: alice bob\nGroupMembers: UUID1 UUID2")).isEmpty)
        #expect(read("Operation not permitted", code: 1).entries == nil)
        #expect(read("GroupMembers: UUID1\n<dscl_cmd> No such key: GroupMembership").entries == nil)
        #expect(read("eServerError", code: 70).entries == nil)
        #expect(read("<dscl_cmd> DS Error: -14136 (eDSRecordNotFound)", code: 56).entries?.count == 1)
        #expect(baseline.apply(read("GroupMembership: alice bob eve\nGroupMembers: UUID1 UUID2 UUID3")).first?.text.contains("eve") == true)
    }

    @MainActor @Test func changedConfigurationReachesNotificationsAndSurvivesRestart() throws {
        let suite = "ConfigurationMonitorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = ActivityLogStore(fileURL: nil)
        var sent = ""
        let monitor = SystemSecurityMonitor(defaults: defaults, activity: log,
            notificationAvailable: { true }, sendNotification: { text, completion in sent = text; completion(nil) })
        var scan = SecurityScan(date: Date(), protections: nil, sessions: [], listeners: [],
            configuration: [.init(id: "test", title: "授权密钥", area: .critical, entries: [:])])
        monitor.apply(scan)
        #expect(monitor.pendingCount == 0)
        let entry = ConfigurationEntry(id: "authorized_keys", fingerprint: "hash", summary: "权限改变")
        scan.configuration = [.init(id: "test", title: "授权密钥", area: .critical, entries: [entry.id: entry])]
        monitor.apply(scan)
        #expect(log.events.first?.kind == .securityConfigurationChanged)
        monitor.flushAlerts()
        #expect(sent.contains("关键安全配置发生变化"))
        #expect(sent.contains("观察到授权密钥新增"))
        let count = log.events.count
        let restarted = SystemSecurityMonitor(defaults: defaults, activity: log, notificationAvailable: { false })
        restarted.apply(scan)
        #expect(log.events.count == count)
        #expect(restarted.pendingCount == 0)
    }
}
