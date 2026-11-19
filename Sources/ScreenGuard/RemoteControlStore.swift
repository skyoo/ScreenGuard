import Combine
import Foundation

struct RemoteControlConfiguration: Codable, Equatable {
    var enabled = false
    var readOnly = true
    var allowedUsers: [String] = []
}

struct RemoteControlCredentials: Codable, Equatable {
    var appID = ""
    var secret = ""
    var token = ""
}

enum RemoteControlValidation {
    static func users(_ input: String, channel: NotificationChannel) throws -> [String] {
        let users = Set(input.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，;；")))
            .filter { !$0.isEmpty })
        guard !users.isEmpty, users.count <= 100 else { throw NotificationSetupError(message: "请填写 1～100 个允许私信控制的用户 ID") }
        for user in users {
            let safe = user.count <= 128 && user.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            guard safe, channel != .telegram || (Int64(user).map { $0 > 0 } == true),
                  channel != .feishu || user.hasPrefix("ou_") else {
                throw NotificationSetupError(message: "用户 ID 无效：Telegram 使用正整数 User ID；飞书使用 ou_ 开头的 Open ID；企微使用成员 UserID")
            }
        }
        return users.sorted()
    }

    static func validate(_ credentials: RemoteControlCredentials, channel: NotificationChannel) throws {
        switch channel {
        case .telegram:
            let parts = credentials.token.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].allSatisfy({ $0.isASCII && $0.isNumber }), !parts[0].isEmpty,
                  parts[1].count >= 10, parts[1].count <= 256,
                  parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
                throw NotificationSetupError(message: "请输入有效的 Telegram Bot Token")
            }
        case .feishu, .weCom:
            guard !credentials.appID.isEmpty, credentials.appID.count <= 128,
                  credentials.appID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
                  !credentials.secret.isEmpty, credentials.secret.count <= 512,
                  !credentials.secret.contains(where: { $0.isWhitespace || $0.isNewline }),
                  channel != .feishu || credentials.appID.hasPrefix("cli_") else {
                throw NotificationSetupError(message: "请填写自建应用 App ID／智能机器人 Bot ID 和对应 Secret；群 Webhook 不能接收私信")
            }
        case .dingTalk: break
        }
    }
}

@MainActor
final class RemoteControlStore: ObservableObject {
    static let shared = RemoteControlStore()
    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private let readSecret: (String) -> String?
    private let writeSecret: (String, String) throws -> Void
    var onChange: ((NotificationChannel) -> Void)?

    init(defaults: UserDefaults = .standard, readSecret: @escaping (String) -> String? = { ScreenGuardKeychain.read(account: $0) },
         writeSecret: @escaping (String, String) throws -> Void = { try ScreenGuardKeychain.write($0, account: $1) }) {
        self.defaults = defaults; self.readSecret = readSecret; self.writeSecret = writeSecret
    }
    func configuration(_ channel: NotificationChannel) -> RemoteControlConfiguration {
        guard let data = defaults.data(forKey: "screenGuard.remote.\(channel.rawValue).v1"),
              let value = try? JSONDecoder().decode(RemoteControlConfiguration.self, from: data) else { return .init() }
        return value
    }
    func credentials(_ channel: NotificationChannel) -> RemoteControlCredentials {
        guard let raw = readSecret("remote-\(channel.rawValue)"), let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(RemoteControlCredentials.self, from: data) else { return .init() }
        return value
    }
    func save(_ channel: NotificationChannel, enabled: Bool, readOnly: Bool, users: String, credentials: RemoteControlCredentials) throws {
        let allowed = enabled ? try RemoteControlValidation.users(users, channel: channel)
            : users.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        if enabled { try RemoteControlValidation.validate(credentials, channel: channel) }
        let secret = try JSONEncoder().encode(credentials)
        try writeSecret(String(decoding: secret, as: UTF8.self), "remote-\(channel.rawValue)")
        let config = RemoteControlConfiguration(enabled: enabled, readOnly: readOnly, allowedUsers: allowed)
        defaults.set(try JSONEncoder().encode(config), forKey: "screenGuard.remote.\(channel.rawValue).v1")
        revision += 1; onChange?(channel)
    }
    func disable(_ channel: NotificationChannel) {
        var config = configuration(channel); config.enabled = false
        if let data = try? JSONEncoder().encode(config) { defaults.set(data, forKey: "screenGuard.remote.\(channel.rawValue).v1") }
        revision += 1; onChange?(channel)
    }
}
