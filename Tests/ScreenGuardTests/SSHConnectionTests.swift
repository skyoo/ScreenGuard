import Foundation
import Testing
@testable import ScreenGuard

struct SSHConnectionTests {
    private let start = Date(timeIntervalSince1970: 1_794_469_200)
    private let path = "/usr/libexec/sshd-session"

    private func event(_ id: String = "a", pid: Int32 = 100, port: Int = 1234) -> SSHAuthenticationEvent {
        .init(id: id, date: start, outcome: .accepted, account: "alice", address: "203.0.113.1", port: port,
              method: "publickey", processID: pid, bootUUID: "boot-a", processPath: path)
    }

    private func sample(_ seconds: TimeInterval, boot: String? = "boot-a", peers: Set<SSHPeer>? = [SSHPeer(address: "203.0.113.1", port: 1234)],
                        processes: [Int32: SSHProcessProbe]? = nil) -> SSHConnectionSample {
        .init(date: start.addingTimeInterval(seconds), bootUUID: boot, peers: peers,
              processes: processes ?? [100: .running(path: path, startedAt: start.addingTimeInterval(-1))])
    }

    @Test func concurrentConnectionsFromSameIPStaySeparateAndOnlySampledOneIsOnline() {
        var tracker = SSHConnectionTracker()
        let events = [event(), event("b", pid: 101, port: 1235)]
        _ = tracker.apply(events: events, sample: sample(600, processes: [
            100: .running(path: path, startedAt: start.addingTimeInterval(-1)),
            101: .running(path: path, startedAt: start.addingTimeInterval(-1))]), authenticatedRead: true)
        #expect(tracker.records.count == 2)
        #expect(tracker.records.first { $0.id == "a" }?.state == .active)
        #expect(tracker.records.first { $0.id == "b" }?.state == .unknown)
        let ended = tracker.apply(events: events, sample: sample(630, peers: [], processes: [100: .absent, 101: .unknown]), authenticatedRead: true)
        #expect(ended.count == 1)
        #expect(ended.first?.summary.contains("10 分 0 秒～10 分 30 秒") == true)
        #expect(tracker.apply(events: events, sample: sample(660, peers: [], processes: [100: .absent]), authenticatedRead: true).isEmpty)
    }

    @Test func reusedPIDAndRebootNeverExtendOldConnection() {
        for reboot in [false, true] {
            var tracker = SSHConnectionTracker()
            _ = tracker.apply(events: [event()], sample: sample(600), authenticatedRead: true)
            let next = sample(630, boot: reboot ? "boot-b" : "boot-a", processes: [100: .running(path: path, startedAt: start.addingTimeInterval(620))])
            let ended = tracker.apply(events: [event()], sample: next, authenticatedRead: true)
            #expect(ended.count == 1)
            #expect(tracker.records.first?.lastConfirmedAt == start.addingTimeInterval(600))
        }
        var tracker = SSHConnectionTracker()
        _ = tracker.apply(events: [event()], sample: sample(600, processes: [100: .running(path: path, startedAt: start.addingTimeInterval(590))]), authenticatedRead: true)
        #expect(tracker.records.first?.state == .unknown)
    }

    @Test func failedProbesAndLongGapsRemainUnknownInsteadOfInventingEndTime() throws {
        var tracker = SSHConnectionTracker()
        _ = tracker.apply(events: [event()], sample: sample(600), authenticatedRead: true)
        let persisted = try JSONEncoder().encode(tracker)
        var restarted = try JSONDecoder().decode(SSHConnectionTracker.self, from: persisted)
        restarted.invalidateLiveState()
        #expect(restarted.records.first?.state == .unknown)
        _ = restarted.apply(events: [], sample: sample(900, peers: nil, processes: [100: .unknown]), authenticatedRead: false)
        #expect(restarted.records.first?.state == .unknown)
        #expect(restarted.records.first?.lastConfirmedAt == start.addingTimeInterval(600))
        let ended = restarted.apply(events: [], sample: sample(3600, peers: [], processes: [100: .absent]), authenticatedRead: false)
        #expect(ended.first?.summary.contains("结束时间未知") == true)
        #expect(ended.first?.summary.contains("至少 10 分") == true)
        #expect(ended.first?.summary.contains("时长约") == false)
    }

    @Test func legacyMetadataAndShortLivedAuthenticationWorkersDoNotProveOnline() {
        var legacy = event("legacy")
        legacy.processID = nil
        var worker = event("worker")
        worker.processPath = "/usr/libexec/sshd-auth"
        var tracker = SSHConnectionTracker()
        _ = tracker.apply(events: [legacy, worker, event("never-seen", pid: 102)],
            sample: sample(600, processes: [100: .running(path: path, startedAt: start.addingTimeInterval(-1)), 102: .absent]), authenticatedRead: true)
        #expect(tracker.records.allSatisfy { $0.state == .unknown })
        #expect(tracker.records.allSatisfy { $0.summary.contains("时长未知") })
    }

    @Test func parsesIPv4IPv6AndRejectsPartialNetworkOutput() {
        let output = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q Local Address Foreign Address (state)
        tcp4 0 0 192.0.2.2.22 203.0.113.1.1234 ESTABLISHED
        tcp6 0 0 2001:db8::2.22 2001:db8::1.1235 ESTABLISHED
        tcp6 0 0 ::ffff:192.0.2.2.22 ::ffff:203.0.113.2.1236 ESTABLISHED
        tcp6 0 0 fe80::1%en0.22 fe80::2%en0.1237 ESTABLISHED
        tcp4 0 0 *.22 *.* LISTEN
        """
        #expect(SSHConnectionReader.peers(.init(output: output, exitCode: 0)) == [
            SSHPeer(address: "203.0.113.1", port: 1234), SSHPeer(address: "2001:db8::1", port: 1235), SSHPeer(address: "203.0.113.2", port: 1236)])
        #expect(SSHConnectionReader.peers(.init(output: "netstat: denied", exitCode: 1)) == nil)
        #expect(SSHConnectionReader.peers(.init(output: output + "\ntcp4 broken", exitCode: 0)) == nil)
    }

    @Test func rootOwnedProcessStartTimesUseUTCAndRejectIncompleteQueries() throws {
        let starts = try #require(SSHConnectionReader.processStartTimes(.init(output:
            "  38844 Thu Nov 12 02:31:28 2026\n41123 Thu Nov 12 03:05:49 2026\n", exitCode: 0)))
        #expect(starts[38844] == Date(timeIntervalSince1970: 1_794_450_688))
        #expect(starts.count == 2)
        #expect(SSHConnectionReader.processStartTimes(.init(output: "ps: operation not permitted", exitCode: 1)) == nil)
        #expect(SSHConnectionReader.processStartTimes(.init(output: "38844 Thu Nov 12", exitCode: 0)) == nil)
        #expect(SSHConnectionReader.processStartTimes(.init(output: "38844 Thu Nov 12 02:31:28 2026 extra", exitCode: 0)) == nil)
    }
}
