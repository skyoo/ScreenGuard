import Darwin
import Foundation
import Testing
@testable import ScreenGuard

struct RuntimeSecurityTests {
    @Test func idleReadingDistinguishesUnknownFromRealZeroWithoutSpawningACommand() {
        #expect(HIDIdleReader.seconds(from: NSNumber(value: 0)) == 0)
        #expect(HIDIdleReader.seconds(from: NSNumber(value: 300_000_000_000)) == 300)
        for invalid: Any in [true, -1, Double.infinity, "123", Data()] { #expect(HIDIdleReader.seconds(from: invalid) == nil) }
    }

    @Test func instanceLockRejectsSecondOwnerAndSurvivesOwnerExitWithoutUnlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sg-lock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        var first: AppInstanceLock? = AppInstanceLock()
        #expect(first?.acquire(directory: dir) == .acquired)
        let second = AppInstanceLock()
        #expect(second.acquire(directory: dir) == .alreadyRunning)
        first = nil
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("instance.lock").path))
        #expect(second.acquire(directory: dir) == .acquired)
    }

    @Test func symlinkLockCannotRedirectLockingOrModifyTarget() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sg-link-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("target")
        try Data("fixture".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("instance.lock"), withDestinationURL: target)
        #expect(AppInstanceLock().acquire(directory: dir) == .unavailable)
        #expect(try String(contentsOf: target) == "fixture")
    }

    @Test func secondSocketServerCannotUnlinkLiveOwnerAndSlowInputHasTotalDeadline() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/sg-sock-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("c.sock").path
        let first = LocalCommandServer(socketPath: path, requestTimeout: 0.15) { _ in "OK first" }
        first.start(); defer { first.stop() }
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: path), Date() < deadline { usleep(10_000) }
        let second = LocalCommandServer(socketPath: path) { _ in "ERR second" }
        second.start(); usleep(80_000); second.stop()
        let slow = try connect(path); defer { close(slow) }
        var byte: UInt8 = 65
        var noSigPipe: Int32 = 1
        _ = setsockopt(slow, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
        let began = Date()
        for _ in 0..<20 { if write(slow, &byte, 1) <= 0 { break }; usleep(50_000) }
        #expect(Date().timeIntervalSince(began) < 0.8)
        let client = try connect(path); defer { close(client) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        let request = Array("status\n".utf8)
        _ = request.withUnsafeBytes { write(client, $0.baseAddress!, $0.count) }
        var response = [UInt8](repeating: 0, count: 100)
        let count = read(client, &response, response.count)
        #expect(count > 0)
        #expect(String(decoding: response.prefix(max(0, count)), as: UTF8.self).contains("OK first"))
        first.stop(); usleep(350_000)
    }

    private func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(fd); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return fd
    }
}
