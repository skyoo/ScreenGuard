import CryptoKit
import Foundation

@MainActor
enum OutboundNotification {
    static var available: Bool { !NotificationChannelStore.shared.activeChannels.isEmpty }
    static func send(_ event: DingTalkNotification.Event, completion: @escaping (String?) -> Void) {
        guard available else { completion(nil); return }
        NotificationDispatcher.shared.send(event, completion: completion)
    }
}

@MainActor
final class NotificationDispatcher {
    struct Target {
        let channel: NotificationChannel
        let identity: String
        let credentials: RobotCredentials
        var generation = ""
    }
    typealias Sender = (Target, DingTalkNotification.Event, String, @escaping (String?) -> Void) -> Void
    static let shared = NotificationDispatcher()
    private let defaults: UserDefaults
    private let targets: () -> [Target]
    private let sender: Sender?
    private let receiptsKey = "screenGuard.notification.receipts.v1"
    private var receipts: [String: Date]

    init(defaults: UserDefaults = .standard, targets: (() -> [Target])? = nil, sender: Sender? = nil) {
        self.defaults = defaults
        self.targets = targets ?? {
            NotificationChannelStore.shared.activeChannels.map { channel in
                let credentials = NotificationChannelStore.shared.credentials(channel)
                let identity: String
                if channel == .dingTalk {
                    let config = DingTalkConfigStore.load()
                    identity = (config?.clientID ?? "") + ":" + (config?.allowedStaffIDs.sorted().joined(separator: ",") ?? "")
                } else {
                    let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                    identity = String(decoding: (try? encoder.encode(credentials)) ?? Data(), as: UTF8.self)
                }
                return Target(channel: channel, identity: identity, credentials: credentials,
                              generation: defaults.string(forKey: channel.generationKey) ?? "")
            }
        }
        self.sender = sender
        receipts = (defaults.dictionary(forKey: receiptsKey) as? [String: Date] ?? [:])
            .filter { Date().timeIntervalSince($0.value) < 86_400 }
    }

    func send(_ event: DingTalkNotification.Event, only: NotificationChannel? = nil, completion: @escaping (String?) -> Void) {
        let selected = targets().filter { only == nil || $0.channel == only }
        guard !selected.isEmpty else { completion("尚未启用通知渠道"); return }
        let message = Self.message(event)
        let retryable = event.argument == "security" || event.argument == "report"
        var remaining = selected.count
        var errors: [String] = [], successes: [String] = []
        for target in selected {
            let parts = target.channel == .dingTalk ? [message] : RobotRequestBuilder.chunks(message, channel: target.channel)
            sendParts(parts, index: 0, target: target, event: event, retryable: retryable) { error in
                let status = error.map { "失败：\($0)" } ?? "已提交"
                self.defaults.set("\(NotificationText.timestamp(Date())) · \(event.title)\(status)",
                                  forKey: "screenGuard.notification.channel.\(target.channel.rawValue).result")
                if let error { errors.append("\(target.channel.title)：\(error)") } else { successes.append(target.channel.title) }
                remaining -= 1
                guard remaining == 0 else { return }
                let result = errors.isEmpty ? "\(event.title)已提交：\(successes.sorted().joined(separator: "、"))"
                    : "\(event.title)部分或全部失败：\(errors.sorted().joined(separator: "；"))"
                self.defaults.set(result, forKey: "screenGuard.notification.lastResult")
                self.defaults.set(Date().timeIntervalSince1970, forKey: "screenGuard.notification.lastAt")
                completion(errors.isEmpty ? nil : errors.sorted().joined(separator: "；"))
            }
        }
    }

    private func sendParts(_ parts: [String], index: Int, target: Target, event: DingTalkNotification.Event,
                           retryable: Bool, completion: @escaping (String?) -> Void) {
        guard index < parts.count else { completion(nil); return }
        guard isCurrent(target) else { completion("发送已取消：通知配置已变更"); return }
        // Stable custom payloads retain successful channel/part receipts across queue retries and restarts.
        let content = target.channel == .dingTalk ? (event.messageText ?? event.argument) : parts[index]
        // The envelope's send time changes per retry. Hash its stable event content instead.
        let receiptContent = target.channel == .dingTalk ? content : "\(event.messageText ?? event.argument)|\(index)"
        let key = Self.digest("\(target.channel.rawValue)|\(target.identity)|\(event.argument)|\(receiptContent)")
        if retryable, let sent = receipts[key], Date().timeIntervalSince(sent) < 86_400 {
            sendParts(parts, index: index + 1, target: target, event: event, retryable: retryable, completion: completion)
            return
        }
        let complete: (String?) -> Void = { error in
            if let error { completion(error); return }
            if retryable {
                self.receipts[key] = Date()
                self.receipts = Dictionary(uniqueKeysWithValues: self.receipts.filter { Date().timeIntervalSince($0.value) < 86_400 }
                    .sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) })
                self.defaults.set(self.receipts, forKey: self.receiptsKey)
            }
            self.sendParts(parts, index: index + 1, target: target, event: event, retryable: retryable, completion: completion)
        }
        if let sender { sender(target, event, parts[index], complete) }
        else if target.channel == .dingTalk { DingTalkNotification.send(event, completion: complete) }
        else {
            Task { @MainActor in
                let error = await RobotNotificationTransport.shared.send(target.channel, credentials: target.credentials, text: parts[index]) { @MainActor [weak self] in
                    self?.isCurrent(target) == true
                }
                complete(error)
            }
        }
    }

    private func isCurrent(_ target: Target) -> Bool {
        targets().contains { $0.channel == target.channel && $0.identity == target.identity && $0.generation == target.generation }
    }

    private static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    static func message(_ event: DingTalkNotification.Event, now: Date = Date(), host: String = ProcessInfo.processInfo.hostName) -> String {
        let text: String
        if let custom = event.messageText { text = custom.trimmingCharacters(in: .whitespacesAndNewlines) }
        else {
            switch event {
            case .launch: text = "🟢 ScreenGuard 已启动"
            case .exit: text = "⏹ ScreenGuard 即将退出\n退出后不再记录或执行自动控制。"
            case .pause: text = "⏸ 自动控制已暂停\n手动操作、记录和安全监测继续。"
            case .resume: text = "▶️ 自动控制已恢复"
            case .test: text = "🔔 ScreenGuard 测试通知"
            case .helperStopped: text = "⚠️ 钉钉私信接收中断"
            case .helperRecovered: text = "🟢 钉钉私信接收已恢复"
            default: text = event.title
            }
        }
        return "\(text)\n\n设备：\(NotificationText.singleLine(host, limit: 120))\n通知时间：\(NotificationText.timestamp(now))\n\n— ScreenGuard"
    }
}
