import Foundation
import Testing
@testable import ScreenGuard

struct ActivityLogStoreTests {
    @Test func auditPersistsActorAndShowsOnlyAuditEvents() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let log = ActivityLogStore(fileURL: url)
        log.record(.appStarted, source: .app)
        log.record(.remoteCommand, source: .dingTalk, detail: "lock", actor: "ab***yz")
        log.record(.commandResult, source: .dingTalk, detail: "lock:completed", actor: "ab***yz")
        let reloaded = ActivityLogStore(fileURL: url)
        let summary = reloaded.auditSummary()
        #expect(summary.contains("ab***yz"))
        #expect(summary.contains("lock:completed"))
        #expect(!summary.contains("ScreenGuard 已启动"))
        #expect(reloaded.events.first?.actor == "ab***yz")
    }

    @Test func oldEventsWithoutActorStillLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"[{"id":"8AF5784E-12E4-43ED-A97A-6D25B272A6F1","date":1000,"kind":"appStarted","source":"app"}]"#
        try Data(old.utf8).write(to: url)
        let log = ActivityLogStore(fileURL: url)
        #expect(log.events.count == 1)
        #expect(log.events.first?.actor == nil)
        #expect(log.saveError == nil)
    }

    @Test func corruptHistoryIsPreservedWhenNewEventsArrive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("corrupt history".utf8)
        try original.write(to: url)
        let log = ActivityLogStore(fileURL: url)
        log.record(.securityDenied, source: .dingTalk, detail: "只读模式")
        #expect(log.saveError != nil)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func observedStateChangesAreRecordedWithoutInventingStartupLogin() {
        let log = ActivityLogStore(fileURL: nil)
        let start = Date(timeIntervalSince1970: 1_000)
        log.observe(SystemState(display: .awake, lock: .unlocked), at: start)
        #expect(log.events.isEmpty)

        log.observeLock(.locked, at: start.addingTimeInterval(5))
        log.observeDisplay(.asleep, at: start.addingTimeInterval(6))
        log.observeDisplay(.awake, at: start.addingTimeInterval(10))
        log.observeLock(.unlocked, at: start.addingTimeInterval(11))
        #expect(log.events.map(\.kind) == [.unlocked, .displayWoke, .displaySlept, .locked])
        #expect(!log.events.map(\.kind).contains(.sessionEntered))
    }

    @Test func eventsPersistAndAdjacentDuplicatesAreSuppressed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let start = Date(timeIntervalSince1970: 1_000)
        let log = ActivityLogStore(fileURL: url)
        log.record(.sessionEntered, source: .system, detail: "切换回当前用户", at: start)
        log.record(.sessionEntered, source: .system, detail: "切换回当前用户",
                   at: start.addingTimeInterval(1))
        #expect(log.events.count == 1)

        let reloaded = ActivityLogStore(fileURL: url)
        #expect(reloaded.events.count == 1)
        #expect(reloaded.events.first?.kind == .sessionEntered)
        #expect(reloaded.events.first?.detail == "切换回当前用户")
    }
}
