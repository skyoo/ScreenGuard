import Foundation

enum DingTalkNotification {
    enum Event {
        case pause
        case resume
        case exit
        case launch
        case test
        case report(String)
        case status(String)
        case security(String)
        case helperStopped
        case helperRecovered

        var argument: String {
            switch self {
            case .pause: return "pause"
            case .resume: return "resume"
            case .exit: return "exit"
            case .launch: return "launch"
            case .test: return "test"
            case .report: return "report"
            case .status: return "status"
            case .security: return "security"
            case .helperStopped: return "helper-stopped"
            case .helperRecovered: return "helper-recovered"
            }
        }

        var messageText: String? {
            switch self {
            case .report(let text), .status(let text), .security(let text): return text
            default: return nil
            }
        }

        var title: String {
            switch self {
            case .pause: return "暂停通知"
            case .resume: return "恢复通知"
            case .exit: return "退出通知"
            case .launch: return "启动通知"
            case .test: return "测试通知"
            case .report: return "定时报告"
            case .status: return "状态通知"
            case .security: return "安全通知"
            case .helperStopped: return "私信接收中断通知"
            case .helperRecovered: return "私信接收恢复通知"
            }
        }
    }

    @discardableResult
    static func send(_ event: Event, completion: @escaping (String?) -> Void) -> Process? {
        guard let config = DingTalkConfigStore.load(), config.enabled else {
            DispatchQueue.main.async { completion(nil) }
            return nil
        }
        guard !config.clientID.isEmpty,
              !config.allowedStaffIDs.isEmpty,
              let secret = ScreenGuardKeychain.read(account: "client-secret"),
              !secret.isEmpty else {
            DispatchQueue.main.async { finish(event, error: "缺少钉钉配置或 Client Secret", completion: completion) }
            return nil
        }
        guard let executableURL = DingTalkExecutable.url else {
            DispatchQueue.main.async { finish(event, error: "未找到钉钉辅助进程", completion: completion) }
            return nil
        }

        let process = Process()
        let inputPipe = Pipe()
        let errorPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = ["-notify", event.argument]
        process.standardInput = inputPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        process.terminationHandler = { finished in
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8)?
                .split(separator: "\n").last.map(String.init)
            DispatchQueue.main.async {
                finish(event, error: finished.terminationStatus == 0
                    ? nil : (detail ?? "辅助进程退出：\(finished.terminationStatus)"), completion: completion)
            }
        }

        do {
            try process.run()
        } catch {
            DispatchQueue.main.async { finish(event, error: error.localizedDescription, completion: completion) }
            return nil
        }
        try? errorPipe.fileHandleForWriting.close()
        try? inputPipe.fileHandleForReading.close()
        do {
            var input = Data("\(secret)\n".utf8)
            if let messageText = event.messageText {
                input.append(try JSONEncoder().encode(messageText))
                input.append(10)
            }
            try inputPipe.fileHandleForWriting.write(contentsOf: input)
            try inputPipe.fileHandleForWriting.close()
        } catch {
            if process.isRunning { process.terminate() }
        }
        return process
    }

    private static func finish(_ event: Event, error: String?, completion: (String?) -> Void) {
        let readableError: String?
        if let error, error.contains("AccessTokenPermissionDenied") {
            readableError = "钉钉缺少“企业内机器人发送消息”权限"
        } else {
            readableError = error
        }
        let result = readableError.map { "\(event.title)失败：\($0)" } ?? "\(event.title)已提交钉钉"
        UserDefaults.standard.set(result, forKey: "screenGuard.notification.lastResult")
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: "screenGuard.dingtalk.health.lastNotificationAt")
        completion(readableError)
    }
}
