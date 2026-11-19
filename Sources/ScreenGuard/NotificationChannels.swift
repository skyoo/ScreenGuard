import Combine
import CryptoKit
import Foundation

enum NotificationChannel: String, Codable, CaseIterable, Identifiable {
    case dingTalk, weCom, feishu, telegram
    var id: String { rawValue }
    var title: String {
        switch self { case .dingTalk: return "钉钉"; case .weCom: return "企业微信"; case .feishu: return "飞书"; case .telegram: return "Telegram" }
    }
    var enabledKey: String { "screenGuard.notification.channel.\(rawValue).enabled" }
    var credentialKey: String { "notification-\(rawValue)" }
    var generationKey: String { "screenGuard.notification.channel.\(rawValue).generation" }
}

struct RobotCredentials: Codable, Equatable {
    var webhook = ""
    var secret = ""
    var token = ""
    var chatID = ""
    var topicID = ""
}

struct NotificationSetupError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class NotificationChannelStore: ObservableObject {
    static let shared = NotificationChannelStore()
    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private let readSecret: (String) -> String?
    private let writeSecret: (String, String) throws -> Void

    init(defaults: UserDefaults = .standard,
         readSecret: @escaping (String) -> String? = { ScreenGuardKeychain.read(account: $0) },
         writeSecret: @escaping (String, String) throws -> Void = { try ScreenGuardKeychain.write($0, account: $1) }) {
        self.defaults = defaults; self.readSecret = readSecret; self.writeSecret = writeSecret
    }

    func enabled(_ channel: NotificationChannel) -> Bool {
        defaults.object(forKey: channel.enabledKey) as? Bool ?? (channel == .dingTalk)
    }

    func credentials(_ channel: NotificationChannel) -> RobotCredentials {
        guard let raw = readSecret(channel.credentialKey), let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(RobotCredentials.self, from: data) else { return RobotCredentials() }
        return value
    }

    func save(_ channel: NotificationChannel, enabled: Bool, credentials: RobotCredentials) throws {
        if channel != .dingTalk {
            if enabled { _ = try RobotRequestBuilder.request(channel, credentials: credentials, text: "ScreenGuard 配置校验") }
            let data = try JSONEncoder().encode(credentials)
            try writeSecret(String(decoding: data, as: UTF8.self), channel.credentialKey)
        }
        defaults.set(enabled, forKey: channel.enabledKey)
        defaults.set(UUID().uuidString, forKey: channel.generationKey)
        revision += 1
    }

    var activeChannels: [NotificationChannel] {
        NotificationChannel.allCases.filter { enabled($0) && ($0 != .dingTalk || DingTalkConfigStore.load()?.enabled == true) }
    }
}

enum RobotRequestBuilder {
    static func request(_ channel: NotificationChannel, credentials c: RobotCredentials, text: String,
                        now: Date = Date()) throws -> URLRequest {
        var body: [String: Any]
        let url: URL
        switch channel {
        case .dingTalk: throw NotificationSetupError(message: "钉钉使用现有企业机器人连接")
        case .weCom:
            guard let parts = URLComponents(string: c.webhook), parts.scheme == "https",
                  parts.host == "qyapi.weixin.qq.com", parts.port == nil, parts.user == nil, parts.password == nil,
                  parts.fragment == nil, parts.path == "/cgi-bin/webhook/send",
                  let items = parts.queryItems, items.count == 1, items[0].name == "key",
                  let key = items[0].value, safeIdentifier(key), let parsed = parts.url else {
                throw NotificationSetupError(message: "请输入企业微信官方群机器人的 HTTPS Webhook")
            }
            url = parsed; body = ["msgtype": "text", "text": ["content": text]]
        case .feishu:
            guard let parts = URLComponents(string: c.webhook), parts.scheme == "https",
                  parts.host == "open.feishu.cn", parts.port == nil, parts.user == nil, parts.password == nil,
                  parts.fragment == nil, parts.query == nil,
                  parts.path.hasPrefix("/open-apis/bot/v2/hook/"),
                  safeIdentifier(String(parts.path.dropFirst("/open-apis/bot/v2/hook/".count))), let parsed = parts.url else {
                throw NotificationSetupError(message: "请输入飞书官方 v2 群机器人的 HTTPS Webhook")
            }
            url = parsed; body = ["msg_type": "text", "content": ["text": text.replacingOccurrences(of: "<at", with: "‹at", options: .caseInsensitive)]]
            if !c.secret.isEmpty {
                let timestamp = String(Int(now.timeIntervalSince1970))
                let key = SymmetricKey(data: Data("\(timestamp)\n\(c.secret)".utf8))
                body["timestamp"] = timestamp
                body["sign"] = Data(HMAC<SHA256>.authenticationCode(for: Data(), using: key)).base64EncodedString()
            }
        case .telegram:
            let tokenParts = c.token.split(separator: ":", omittingEmptySubsequences: false)
            guard tokenParts.count == 2, !tokenParts[0].isEmpty,
                  tokenParts[0].allSatisfy({ $0.isASCII && $0.isNumber }), safeIdentifier(String(tokenParts[1])),
                  validChat(c.chatID), c.topicID.isEmpty || (Int64(c.topicID).map { $0 > 0 } == true),
                  let parsed = URL(string: "https://api.telegram.org/bot\(c.token)/sendMessage") else {
                throw NotificationSetupError(message: "请检查 Telegram Bot Token、Chat ID 和可选的话题 ID")
            }
            url = parsed
            body = ["chat_id": c.chatID, "text": text, "link_preview_options": ["is_disabled": true]]
            if let topic = Int64(c.topicID), topic > 0 { body["message_thread_id"] = topic }
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    private static func safeIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 512 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
    private static func validChat(_ text: String) -> Bool {
        if text.hasPrefix("@") { return safeIdentifier(String(text.dropFirst())) }
        return Int64(text).map { $0 != 0 } == true
    }

    static func validateResponse(_ channel: NotificationChannel, data: Data, status: Int) throws {
        guard (200...299).contains(status) else { throw NotificationSetupError(message: "HTTP \(status)，请检查网络或机器人配置") }
        guard data.count <= 128_000, let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotificationSetupError(message: "机器人返回了无效响应")
        }
        if channel == .telegram, let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue { return }
        let code = value[channel == .weCom ? "errcode" : "code"] as? NSNumber
        if channel != .telegram, let code, CFGetTypeID(code) != CFBooleanGetTypeID(), code.doubleValue == 0 { return }
        let errorCode = channel == .telegram ? (value["error_code"] as? NSNumber)?.intValue : code?.intValue
        // Do not persist provider descriptions: they may echo credentials or message contents.
        throw NotificationSetupError(message: "机器人拒绝消息\(errorCode.map { "（错误码 \($0)）" } ?? "（缺少成功标记）")")
    }

    static func chunks(_ text: String, channel: NotificationChannel) -> [String] {
        // UTF-8 also bounds Telegram's character/UTF-16 limit, including emoji.
        let limit = channel == .weCom ? 1800 : (channel == .telegram ? 3400 : 10_000)
        var chunks: [String] = [], current = "", size = 0
        for character in text {
            let part = String(character)
            if size + part.utf8.count > limit, !current.isEmpty { chunks.append(current); current = ""; size = 0 }
            // A pathological grapheme can exceed the limit. Split it by Unicode scalar.
            for scalar in part.unicodeScalars {
                let fragment = String(scalar)
                if size + fragment.utf8.count > limit { chunks.append(current); current = ""; size = 0 }
                current += fragment; size += fragment.utf8.count
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.count <= 1 ? chunks : chunks.enumerated().map { "ScreenGuard · \($0.offset + 1)/\(chunks.count)\n\($0.element)" }
    }
}

private final class NoRobotRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

actor RobotNotificationTransport {
    static let shared = RobotNotificationTransport()
    private let session: URLSession
    private var nextSend: [NotificationChannel: Date] = [:]
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 8
        session = URLSession(configuration: configuration, delegate: NoRobotRedirects(), delegateQueue: nil)
    }
    func send(_ channel: NotificationChannel, credentials: RobotCredentials, text: String,
              permitted: @escaping @Sendable () async -> Bool = { true }) async -> String? {
        guard await permitted() else { return "发送已取消：通知配置已变更" }
        let now = Date(), scheduled = max(now, nextSend[channel] ?? now)
        nextSend[channel] = scheduled.addingTimeInterval(channel == .weCom ? 3.1 : (channel == .telegram ? 1.1 : 0.25))
        do {
            let delay = scheduled.timeIntervalSinceNow
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard await permitted() else { return "发送已取消：通知配置已变更" }
            let request = try RobotRequestBuilder.request(channel, credentials: credentials, text: text)
            let (data, response) = try await session.data(for: request)
            try RobotRequestBuilder.validateResponse(channel, data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
            return nil
        } catch let error as NotificationSetupError { return error.message }
        catch { return "网络发送失败或超时，请检查到该平台的连接" }
    }
}
