import CryptoKit
import Darwin
import Foundation

enum ConfigurationArea: String, Codable {
    case critical, startup
}

struct ConfigurationEntry: Codable, Equatable, Identifiable {
    let id: String
    let fingerprint: String
    let summary: String
    var program: String? = nil
}

struct ConfigurationObservation {
    let id: String
    let title: String
    let area: ConfigurationArea
    // nil means incomplete/unreadable, never an empty directory.
    let entries: [String: ConfigurationEntry]?
}

struct ConfigurationChange {
    let kind: ActivityKind
    let text: String
}

struct SecurityConfigurationBaseline: Codable {
    private(set) var entries: [String: [String: ConfigurationEntry]] = [:]
    private var readable: [String: Bool] = [:]

    mutating func apply(_ observation: ConfigurationObservation) -> [ConfigurationChange] {
        defer { readable[observation.id] = observation.entries != nil }
        guard let current = observation.entries else {
            return readable[observation.id] == true
                ? [.init(kind: .securityCoverageGap, text: "\(observation.title)读取失败或采样不完整；保留原基线，变化未知")]
                : []
        }
        defer { entries[observation.id] = current }
        guard let previous = entries[observation.id] else { return [] }
        let kind: ActivityKind = observation.area == .startup ? .startupItemChanged : .securityConfigurationChanged
        return Set(previous.keys).union(current.keys).sorted().compactMap { key in
            let before = previous[key], after = current[key]
            guard before != after else { return nil }
            let action = before == nil ? "新增" : (after == nil ? "删除" : "修改")
            let old = before.map { "；原：\($0.summary) [\($0.fingerprint.prefix(10))]" } ?? ""
            let new = after.map { "；现：\($0.summary) [\($0.fingerprint.prefix(10))]" } ?? ""
            return ConfigurationChange(kind: kind, text: "观察到\(observation.title)\(action)：\(NotificationText.singleLine(key, limit: 200))\(old)\(new)")
        }
    }
}

enum SecurityConfigurationReader {
    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ConfigurationObservation] {
        var result = [
            files(id: "ssh.userKeys", title: "当前用户 SSH 授权密钥", area: .critical,
                  paths: [home.appendingPathComponent(".ssh/authorized_keys").path,
                          home.appendingPathComponent(".ssh/authorized_keys2").path]),
            files(id: "ssh.config", title: "SSH 服务配置", area: .critical, paths: ["/etc/ssh/sshd_config"]),
            directory(id: "ssh.includes", title: "SSH 配置片段", area: .critical,
                      path: "/etc/ssh/sshd_config.d", suffix: ".conf"),
            directory(id: "startup.user", title: "用户自启动项", area: .startup,
                      path: home.appendingPathComponent("Library/LaunchAgents").path, suffix: ".plist"),
            directory(id: "startup.agents", title: "系统 LaunchAgents", area: .startup,
                      path: "/Library/LaunchAgents", suffix: ".plist"),
            directory(id: "startup.daemons", title: "系统 LaunchDaemons", area: .startup,
                      path: "/Library/LaunchDaemons", suffix: ".plist")
        ]
        for (group, title) in [("admin", "管理员成员"), ("com.apple.access_ssh", "SSH 允许组")] {
            let command = SecurityCommandRunner.run("/usr/bin/dscl", [".", "-read", "/Groups/\(group)", "GroupMembership", "GroupMembers"])
            result.append(groupObservation(group, title: title, result: command))
        }
        return result
    }

    static func groupObservation(_ group: String, title: String, result: SecurityCommandResult) -> ConfigurationObservation {
        let id = "directory.\(group)"
        let missing = result.exitCode != nil && result.exitCode != 0 && result.output.contains("eDSRecordNotFound")
        var entry: ConfigurationEntry?
        if missing {
            entry = .init(id: id, fingerprint: digest(Data("absent".utf8)), summary: "允许组不存在；服务开关需另行核对")
        } else if result.succeeded {
            // Canonicalize member order to avoid directory-service ordering noise.
            var members: [String: [String]] = [:]
            var attribute: String?
            var valid = true
            for line in result.output.split(separator: "\n") {
                if let colon = line.firstIndex(of: ":") {
                    let key = String(line[..<colon])
                    guard ["GroupMembership", "GroupMembers"].contains(key), members[key] == nil else { valid = false; break }
                    attribute = key
                    members[key] = line[line.index(after: colon)...].split(whereSeparator: \.isWhitespace).map(String.init)
                } else if let attribute, line.first?.isWhitespace == true {
                    members[attribute, default: []] += line.split(whereSeparator: \.isWhitespace).map(String.init)
                } else { valid = false; break }
            }
            // Missing attributes can mean an incomplete query. Do not invent an empty group.
            if valid, !members.isEmpty, !result.output.contains("Error") {
                let canonical = members.keys.sorted().map { "\($0):\(members[$0]!.sorted().joined(separator: ","))" }.joined(separator: "\n")
                let names = (members["GroupMembership"] ?? []).sorted().joined(separator: ", ")
                let summary = names.isEmpty ? "未列出直接用户名；含 \(members["GroupMembers"]?.count ?? 0) 个成员 UUID" : "直接成员：\(NotificationText.singleLine(names, limit: 180))"
                entry = .init(id: id, fingerprint: digest(Data(canonical.utf8)), summary: summary)
            }
        }
        return .init(id: id, title: title, area: .critical, entries: entry.map { [id: $0] })
    }

    static func files(id: String, title: String, area: ConfigurationArea, paths: [String]) -> ConfigurationObservation {
        var entries: [String: ConfigurationEntry] = [:]
        var bytes = 0
        let deadline = Date().addingTimeInterval(5)
        for path in paths {
            guard Date() < deadline else { return .init(id: id, title: title, area: area, entries: nil) }
            switch readFile(path, startup: area == .startup) {
            case .missing: continue
            case .unreadable: return .init(id: id, title: title, area: area, entries: nil)
            case .entry(let entry, let size):
                bytes += size
                guard bytes <= 8 * 1_048_576 else { return .init(id: id, title: title, area: area, entries: nil) }
                entries[path] = entry
            }
        }
        return .init(id: id, title: title, area: area, entries: entries)
    }

    static func directory(id: String, title: String, area: ConfigurationArea, path: String, suffix: String) -> ConfigurationObservation {
        var before = stat()
        if lstat(path, &before) != 0 {
            return .init(id: id, title: title, area: area, entries: errno == ENOENT ? [:] : nil)
        }
        // Do not traverse directory links or special files.
        guard before.st_mode & S_IFMT == S_IFDIR,
              let names = try? FileManager.default.contentsOfDirectory(atPath: path), names.count <= 2_000 else {
            return .init(id: id, title: title, area: area, entries: nil)
        }
        let paths = names.filter { $0.hasSuffix(suffix) }.sorted().map { URL(fileURLWithPath: path).appendingPathComponent($0).path }
        let result = files(id: id, title: title, area: area, paths: paths)
        var after = stat()
        guard lstat(path, &after) == 0, stable(before, after),
              let latest = try? FileManager.default.contentsOfDirectory(atPath: path), Set(names) == Set(latest) else {
            return .init(id: id, title: title, area: area, entries: nil)
        }
        // A child disappearing mid-scan is a partial observation, not a confirmed deletion.
        guard result.entries?.count == paths.count else { return .init(id: id, title: title, area: area, entries: nil) }
        return result
    }

    private enum FileRead { case missing, unreadable, entry(ConfigurationEntry, Int) }

    private static func readFile(_ path: String, startup: Bool) -> FileRead {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .missing : .unreadable }
        let metadata = "uid=\(info.st_uid),gid=\(info.st_gid),mode=\(String(info.st_mode & 0o7777, radix: 8))"
        if info.st_mode & S_IFMT == S_IFLNK {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return .unreadable }
            return .entry(.init(id: path, fingerprint: digest(Data((metadata + "|link|" + target).utf8)),
                                summary: "符号链接（目标未读取），\(metadata)"), 0)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1_048_576 else { return .unreadable }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard fstat(fd, &opened) == 0, stable(info, opened) else { return .unreadable }
        let data: Data
        do { data = try handle.read(upToCount: 1_048_577) ?? Data() }
        catch { return .unreadable }
        guard data.count <= 1_048_576, data.count == Int(opened.st_size) else { return .unreadable }
        var after = stat(), atPath = stat()
        guard fstat(fd, &after) == 0, lstat(path, &atPath) == 0,
              stable(opened, after), stable(after, atPath) else { return .unreadable }
        let fingerprint = digest(Data(metadata.utf8) + data)
        var summary = metadata
        var program: String?
        if startup {
            if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                let label = (plist["Label"] as? String).map { NotificationText.singleLine($0, limit: 100) } ?? "未指定 Label"
                let executable = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
                if let executable, executable.hasPrefix("/"), executable.count <= 1_024 { program = executable }
                let startup = "RunAtLoad=\((plist["RunAtLoad"] as? Bool) == true ? "是" : "否")，KeepAlive=\(plist["KeepAlive"] == nil || (plist["KeepAlive"] as? Bool) == false ? "否" : "是/条件启动")"
                summary = "\(label)；程序 \(NotificationText.singleLine(executable ?? "未指定", limit: 180))；\(startup)；\(metadata)"
            } else { summary = "无法解析的 plist；\(metadata)" }
        }
        return .entry(.init(id: path, fingerprint: fingerprint, summary: summary, program: program), data.count)
    }

    private static func stable(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_mode == b.st_mode &&
        a.st_uid == b.st_uid && a.st_gid == b.st_gid && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func signature(for program: String) -> String {
        guard program.hasPrefix("/"), program.count <= 1_024 else { return "未知：未提供可检查的绝对路径" }
        let verify = SecurityCommandRunner.run("/usr/bin/codesign", ["--verify", "--strict", program])
        guard verify.succeeded else {
            return verify.exitCode == nil ? "未知：签名查询失败或超时" : "签名未验证通过（可能未签名或验证失败）"
        }
        let display = SecurityCommandRunner.run("/usr/bin/codesign", ["--display", "--verbose=2", program])
        guard display.succeeded else { return "签名验证通过；签名信息读取失败" }
        let identity = display.output.split(separator: "\n").filter {
            $0.hasPrefix("Identifier=") || $0.hasPrefix("TeamIdentifier=") || $0.hasPrefix("Signature=")
        }.map { NotificationText.singleLine(String($0), limit: 140) }.joined(separator: "；")
        return "签名验证通过；\(identity)（不代表程序行为可信）"
    }
}
