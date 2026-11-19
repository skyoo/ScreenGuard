import Darwin
import Foundation

final class AppInstanceLock {
    enum Result { case acquired, alreadyRunning, unavailable }
    static let shared = AppInstanceLock()
    private var fd: Int32 = -1

    func acquire(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ScreenGuard")) -> Result {
        guard fd < 0 else { return .acquired }
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { return .unavailable }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              chmod(directory.path, 0o700) == 0 else { return .unavailable }
        let candidate = open(directory.appendingPathComponent("instance.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard candidate >= 0 else { return .unavailable }
        guard fstat(candidate, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, fchmod(candidate, 0o600) == 0 else { close(candidate); return .unavailable }
        guard flock(candidate, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK; close(candidate)
            return busy ? .alreadyRunning : .unavailable
        }
        fd = candidate
        return .acquired
    }

    deinit { if fd >= 0 { close(fd) } } // Keep the lock file; unlinking allows two independent locks.
}
