import Foundation
import Darwin

enum ProtectionStatus: String, Codable {
    case enabled, disabled, unknown

    var title: String {
        switch self {
        case .enabled: return "已开启"
        case .disabled: return "未开启"
        case .unknown: return "未知"
        }
    }
}

enum ProtectionCheck: String, CaseIterable, Identifiable {
    case firewall, fileVault, gatekeeper, sip
    var id: String { rawValue }
    var title: String {
        switch self {
        case .firewall: return "防火墙"
        case .fileVault: return "FileVault 磁盘保护"
        case .gatekeeper: return "Gatekeeper 应用检查"
        case .sip: return "SIP 系统完整性保护"
        }
    }

    var command: (String, [String]) {
        switch self {
        case .firewall: return ("/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"])
        case .fileVault: return ("/usr/bin/fdesetup", ["status"])
        case .gatekeeper: return ("/usr/sbin/spctl", ["--status"])
        case .sip: return ("/usr/bin/csrutil", ["status"])
        }
    }

    // Match known complete output. Failure, unfamiliar output and partial SIP remain unknown.
    func parse(_ result: SecurityCommandResult) -> ProtectionStatus {
        guard result.succeeded else { return .unknown }
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch self {
        case .firewall:
            if output == "firewall is enabled. (state = 1)" { return .enabled }
            if output == "firewall is disabled. (state = 0)" { return .disabled }
        case .fileVault:
            if output == "filevault is on." { return .enabled }
            if output == "filevault is off." { return .disabled }
        case .gatekeeper:
            if output == "assessments enabled" { return .enabled }
            if output == "assessments disabled" { return .disabled }
        case .sip:
            if output == "system integrity protection status: enabled." { return .enabled }
            if output == "system integrity protection status: disabled." { return .disabled }
        }
        return .unknown
    }
}

struct SecurityCommandResult {
    let output: String
    let exitCode: Int32?
    var succeeded: Bool { exitCode == 0 }
}

enum SecurityCommandRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 3, utc: Bool = false) -> SecurityCommandResult {
        // A private temporary file avoids a full pipe blocking the child before its deadline.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("screenguard-check-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                              attributes: [.posixPermissions: 0o600]) else {
            return SecurityCommandResult(output: "", exitCode: nil)
        }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let output = try? FileHandle(forUpdating: url) else {
            return SecurityCommandResult(output: "", exitCode: nil)
        }
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "LANG": "C"]
        if utc { process.environment?["TZ"] = "UTC" }
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return SecurityCommandResult(output: "", exitCode: nil) }
        guard done.wait(timeout: .now() + timeout) == .success else {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 0.5) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 0.5)
            }
            return SecurityCommandResult(output: "", exitCode: nil)
        }
        try? output.seek(toOffset: 0)
        guard let data = try? output.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let text = String(data: data, encoding: .utf8) else {
            return SecurityCommandResult(output: "", exitCode: nil)
        }
        return SecurityCommandResult(output: text, exitCode: process.terminationStatus)
    }
}

struct RemoteTerminalSession: Hashable, Identifiable {
    let user: String
    let terminal: String
    let host: String
    let login: String
    var id: String { "\(user)|\(terminal)|\(host)|\(login)" }
    var summary: String { "\(user) · \(terminal) · 来源 \(host)" }
}

struct TCPListener: Hashable, Identifiable {
    let address: String
    let port: Int
    var id: String { "\(address):\(port)" }
    var summary: String {
        let hint = port == 22 ? "（常用于 SSH）" : (port == 5900 ? "（常用于屏幕共享）" : "")
        return "\(address):\(port)\(hint)"
    }
}

enum SecurityObservationParser {
    static func remoteSessions(_ result: SecurityCommandResult) -> [RemoteTerminalSession]? {
        guard result.succeeded else { return nil }
        var sessions: [RemoteTerminalSession] = []
        for line in result.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 4 else { return nil }
            guard let start = line.lastIndex(of: "("), line.hasSuffix(")") else { continue }
            let host = String(line[line.index(after: start)..<line.index(before: line.endIndex)])
            guard !host.isEmpty, !host.hasPrefix(":"), host != "localhost" else { continue }
            sessions.append(RemoteTerminalSession(user: fields[0], terminal: fields[1], host: host,
                                                  login: fields.dropFirst(2).dropLast().joined(separator: " ")))
        }
        return Array(Set(sessions)).sorted { $0.id < $1.id }
    }

    static func listeners(_ result: SecurityCommandResult) -> [TCPListener]? {
        guard result.succeeded, result.output.contains("Proto"), result.output.contains("Local Address") else { return nil }
        var listeners = Set<TCPListener>()
        for line in result.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.first == "tcp4" || fields.first == "tcp6" else { continue }
            guard fields.count >= 6 else { return nil }
            guard fields[5] == "LISTEN" else { continue }
            guard let dot = fields[3].lastIndex(of: "."), let port = Int(fields[3][fields[3].index(after: dot)...]),
                  (1...65535).contains(port) else { return nil }
            let address = String(fields[3][..<dot])
            guard !isLoopback(address) else { continue }
            listeners.insert(TCPListener(address: address, port: port))
        }
        return listeners.sorted { $0.port == $1.port ? $0.address < $1.address : $0.port < $1.port }
    }

    private static func isLoopback(_ address: String) -> Bool {
        address.hasPrefix("127.") || address == "::1" || address.hasPrefix("::ffff:127.")
    }
}

struct SecurityScan {
    let date: Date
    let protections: [String: ProtectionStatus]?
    let sessions: [RemoteTerminalSession]?
    let listeners: [TCPListener]?
    var authentication: SSHAuthenticationRead? = nil
    var authenticationQueried = false
    var configuration: [ConfigurationObservation]? = nil
    var localAuthentication: LocalAuthenticationRead? = nil
    var localAuthenticationQueried = false
    var connectionSample: SSHConnectionSample? = nil
    var settings: [SecuritySettingObservation]? = nil
}

enum SystemSecurityReader {
    static func scan(includeProtections: Bool, authenticationSince: Date? = nil, includeConfiguration: Bool = false,
                     localAuthenticationSince: Date? = nil, connectionRecords: [SSHConnectionRecord]? = nil) -> SecurityScan {
        let protections: [String: ProtectionStatus]? = includeProtections
            ? Dictionary(uniqueKeysWithValues: ProtectionCheck.allCases.map { check in
                let (executable, arguments) = check.command
                return (check.rawValue, check.parse(SecurityCommandRunner.run(executable, arguments)))
            }) : nil
        var scan = SecurityScan(date: Date(), protections: protections,
                            sessions: SecurityObservationParser.remoteSessions(SecurityCommandRunner.run("/usr/bin/who", [])),
                            listeners: SecurityObservationParser.listeners(SecurityCommandRunner.run("/usr/sbin/netstat", ["-an", "-p", "tcp"])))
        if let authenticationSince {
            scan.authentication = SSHAuthenticationReader.read(since: authenticationSince)
            scan.authenticationQueried = true
        }
        if includeConfiguration {
            scan.configuration = SecurityConfigurationReader.scan()
            scan.settings = SecuritySettingsReader.scan()
        }
        if let localAuthenticationSince {
            scan.localAuthentication = LocalAuthenticationReader.read(since: localAuthenticationSince)
            scan.localAuthenticationQueried = true
        }
        if let connectionRecords {
            scan.connectionSample = SSHConnectionReader.sample(events: scan.authentication?.events ?? [], records: connectionRecords)
        }
        return scan
    }
}

struct AwayGuard {
    private(set) var requestedAt: Date?
    private(set) var active = false
    private var lastLock: LockState?
    private var lastDisplay: DisplayState?

    var title: String {
        requestedAt == nil ? "未布防" : (active ? "离开布防中" : "等待锁屏后布防")
    }

    mutating func arm(lock: LockState, at date: Date = Date()) {
        requestedAt = date
        active = lock == .locked
        lastLock = lock == .unknown ? nil : lock
        lastDisplay = nil
    }

    mutating func disarm() { self = AwayGuard() }

    mutating func observe(_ state: SystemState) -> [String] {
        defer {
            if state.lock != .unknown { lastLock = state.lock }
            if state.display != .unknown { lastDisplay = state.display }
        }
        guard requestedAt != nil else { return [] }
        guard active else {
            if state.lock == .locked { active = true }
            return []
        }
        var events: [String] = []
        if lastLock == .locked && state.lock == .unlocked { events.append("布防期间当前会话已解锁") }
        if lastDisplay == .asleep && (state.display == .awake || state.display == .partiallyAsleep) {
            events.append("布防期间显示器亮屏（可能由系统或外设触发）")
        }
        return events
    }
}
