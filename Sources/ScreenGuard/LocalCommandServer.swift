import Darwin
import Foundation

final class LocalCommandServer {
    static let socketPath: String = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        _ = chmod(base.path, 0o700)
        return base.appendingPathComponent("command.sock").path
    }()

    private let handler: (String) -> String
    private let queue = DispatchQueue(label: "local.skyoo.ScreenGuard.command-server", qos: .utility)
    private var serverFD: Int32 = -1
    private var running = false
    private let stateLock = NSLock()
    private let path: String
    private let requestTimeout: TimeInterval
    private var ownedNode: (dev_t, ino_t)?

    init(socketPath: String = LocalCommandServer.socketPath, requestTimeout: TimeInterval = 3, handler: @escaping (String) -> String) {
        self.handler = handler; self.path = socketPath; self.requestTimeout = requestTimeout
    }

    private var isRunning: Bool { stateLock.lock(); defer { stateLock.unlock() }; return running }

    func start() {
        stateLock.lock()
        guard !running else { stateLock.unlock(); return }
        running = true
        stateLock.unlock()
        queue.async { [weak self] in
            self?.listen()
        }
    }

    func stop() {
        stateLock.lock(); running = false; stateLock.unlock()
        // The listener owns its descriptor and path. It exits within the poll /
        // absolute request deadline, so stop cannot close a reused descriptor.
    }

    deinit {
        stop()
    }

    private func listen() {
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK, existing.st_uid == geteuid(), socketIsStale() else { return }
            guard unlink(path) == 0 else { return }
        } else if errno != ENOENT { return }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        serverFD = fd

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8) + [0]
        guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            serverFD = -1
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: pathBytes)
        }

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 4) == 0 else {
            close(fd)
            serverFD = -1
            return
        }
        _ = chmod(path, mode_t(S_IRUSR | S_IWUSR))

        var node = stat()
        if lstat(path, &node) == 0 { ownedNode = (node.st_dev, node.st_ino) }
        defer {
            var current = stat()
            if let ownedNode, lstat(path, &current) == 0, current.st_dev == ownedNode.0, current.st_ino == ownedNode.1 { unlink(path) }
        }
        while isRunning {
            var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&readiness, 1, 250) > 0, readiness.revents & Int16(POLLIN) != 0 else { continue }
            let client = accept(fd, nil, nil)
            guard client >= 0 else {
                if isRunning { continue }
                break
            }
            handle(client)
        }

        close(fd)
        serverFD = -1
    }

    private func socketIsStale() -> Bool {
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        _ = fcntl(probe, F_SETFL, O_NONBLOCK)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        return result < 0 && errno == ECONNREFUSED
    }

    private func handle(_ clientFD: Int32) {
        defer { close(clientFD) }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid() else { return }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        _ = setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))

        var request = Data()
        var byte: UInt8 = 0
        var complete = false
        let deadline = ProcessInfo.processInfo.systemUptime + requestTimeout
        while request.count < 1024 && isRunning {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return }
            var readiness = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
            guard poll(&readiness, 1, Int32(max(1, remaining * 1000))) > 0 else { return }
            let count = read(clientFD, &byte, 1)
            guard count > 0 else { return }
            if byte == 10 { complete = true; break }
            request.append(byte)
        }

        guard complete else {
            writeResponse("ERR request too long", to: clientFD)
            return
        }

        guard let command = String(data: request, encoding: .utf8) else {
            writeResponse("ERR invalid utf8", to: clientFD)
            return
        }
        writeResponse(handler(command.trimmingCharacters(in: .whitespacesAndNewlines)), to: clientFD)
    }

    private func writeResponse(_ response: String, to fd: Int32) {
        var data = Data(response.utf8)
        data.append(10)
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = write(fd, baseAddress.advanced(by: offset), rawBuffer.count - offset)
                guard written > 0 else { break }
                offset += written
            }
        }
    }
}
