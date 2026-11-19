import CoreFoundation
import Foundation

enum SecuritySetting: String, Codable, CaseIterable, Identifiable {
    case firewall, fileVault, gatekeeper, sip, remoteLogin, screenSharing, passwordRequired, passwordDelay
    var id: String { rawValue }
    var title: String {
        switch self {
        case .firewall: return "防火墙"
        case .fileVault: return "FileVault"
        case .gatekeeper: return "Gatekeeper"
        case .sip: return "SIP"
        case .remoteLogin: return "远程登录（SSH 服务配置）"
        case .screenSharing: return "屏幕共享服务配置"
        case .passwordRequired: return "屏保/唤醒后要求密码"
        case .passwordDelay: return "要求密码的延迟"
        }
    }
    var guidance: String {
        switch self {
        case .remoteLogin, .screenSharing: return "系统设置 → 通用 → 共享；配置启用不代表公网可达，允许用户需在共享设置中核对。"
        case .passwordRequired, .passwordDelay: return "系统设置 → 锁定屏幕 → 屏幕保护程序启动或显示器关闭后要求输入密码；未读到偏好时请在系统设置中核对。"
        case .firewall: return "系统设置 → 网络 → 防火墙。"
        case .fileVault, .gatekeeper: return "系统设置 → 隐私与安全性。"
        case .sip: return "系统完整性保护由 macOS 管理；此处仅显示检查结果。"
        }
    }
}

enum SecurityActualValue: Codable, Equatable {
    case enabled, disabled, seconds(Int), unknown
    var title: String {
        switch self {
        case .enabled: return "已开启"
        case .disabled: return "未开启"
        case .seconds(let value): return value == 2_147_483_647 ? "不要求密码（配置值）" : (value == 0 ? "立即" : "\(value) 秒")
        case .unknown: return "未知"
        }
    }
}

struct SecuritySettingObservation: Codable, Equatable, Identifiable {
    let setting: SecuritySetting
    let value: SecurityActualValue
    var id: String { setting.rawValue }
}

enum SecurityExpectedMode: String, Codable, CaseIterable {
    case ignore, enabled, disabled
    var title: String { switch self { case .ignore: return "不判断"; case .enabled: return "期望开启"; case .disabled: return "期望关闭" } }
}

enum SecurityCompliance: String {
    case ignored, matches, deviates, unknown
    var title: String { switch self { case .ignored: return "未设置预期"; case .matches: return "符合预期"; case .deviates: return "偏离预期"; case .unknown: return "未知，无法判断" } }
}

struct SecurityExpectationPreferences: Codable {
    var rules: [String: SecurityExpectedMode] = [:]
    var maximumPasswordDelaySeconds = 0
    func mode(for setting: SecuritySetting) -> SecurityExpectedMode {
        rules[setting.rawValue] ?? ([.remoteLogin, .screenSharing].contains(setting) ? .ignore : .enabled)
    }
    func comparison(_ observation: SecuritySettingObservation) -> SecurityCompliance {
        let mode = mode(for: observation.setting)
        guard mode != .ignore else { return .ignored }
        guard observation.value != .unknown else { return .unknown }
        if observation.setting == .passwordDelay {
            guard case .seconds(let seconds) = observation.value else { return .unknown }
            return seconds != 2_147_483_647 && seconds <= maximumPasswordDelaySeconds ? .matches : .deviates
        }
        return observation.value == (mode == .enabled ? .enabled : .disabled) ? .matches : .deviates
    }
}

struct SecuritySettingsBaseline: Codable {
    private var known: [String: SecurityActualValue] = [:]
    private var readable: [String: Bool] = [:]
    mutating func apply(_ observation: SecuritySettingObservation) -> ConfigurationChange? {
        let id = observation.id
        defer { readable[id] = observation.value != .unknown }
        guard observation.value != .unknown else {
            return readable[id] == true ? .init(kind: .securityCoverageGap, text: "\(observation.setting.title)读取失败，配置状态未知，保留上次确认值") : nil
        }
        defer { known[id] = observation.value }
        guard let previous = known[id], previous != observation.value else { return nil }
        return .init(kind: .securityConfigurationChanged, text: "\(observation.setting.title)：\(previous.title) → \(observation.value.title)")
    }
}

enum SecuritySettingsReader {
    static func scan() -> [SecuritySettingObservation] {
        let launchd = parseServices(SecurityCommandRunner.run("/bin/launchctl", ["print-disabled", "system"]))
        let services: [(SecuritySetting, String, String)] = [
            (.remoteLogin, "com.openssh.sshd", "/System/Library/LaunchDaemons/ssh.plist"),
            (.screenSharing, "com.apple.screensharing", "/System/Library/LaunchDaemons/com.apple.screensharing.plist")]
        var result = services.map { setting, label, file in
            let data = try? Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe)
            return SecuritySettingObservation(setting: setting, value: service(label, overrides: launchd, defaultsData: data))
        }
        result += passwordObservations(required: preference("askForPassword"), delay: preference("askForPasswordDelay"))
        return result
    }

    private static func preference(_ key: String) -> CFPropertyList? {
        let app = "com.apple.screensaver" as CFString
        return CFPreferencesCopyValue(key as CFString, app, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            ?? CFPreferencesCopyAppValue(key as CFString, app)
    }

    static func passwordObservations(required: Any?, delay: Any?) -> [SecuritySettingObservation] {
        var requireValue: SecurityActualValue = .unknown, delayValue: SecurityActualValue = .unknown
        if let value = required as? NSNumber, value.doubleValue == 0 || value.doubleValue == 1 { requireValue = value.boolValue ? .enabled : .disabled }
        if let value = delay as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite,
           value.doubleValue >= 0, value.doubleValue <= 2_147_483_647, value.doubleValue.rounded() == value.doubleValue { delayValue = .seconds(value.intValue) }
        return [.init(setting: .passwordRequired, value: requireValue), .init(setting: .passwordDelay, value: delayValue)]
    }

    static func parseServices(_ result: SecurityCommandResult) -> [String: Bool]? {
        guard result.succeeded else { return nil }
        let lines = result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.first == "disabled services = {", lines.last == "}" else { return nil }
        let regex = try! NSRegularExpression(pattern: "^\"([^\"]+)\"\\s+=>\\s+(enabled|disabled|true|false)$")
        var values: [String: Bool] = [:]
        for line in lines.dropFirst().dropLast() {
            guard let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  let keyRange = Range(match.range(at: 1), in: line), let valueRange = Range(match.range(at: 2), in: line) else { return nil }
            let key = String(line[keyRange]), value = String(line[valueRange])
            guard values[key] == nil else { return nil }
            values[key] = value == "enabled" || value == "false"
        }
        return values
    }

    static func service(_ label: String, overrides: [String: Bool]?, defaultsData: Data?) -> SecurityActualValue {
        guard let overrides else { return .unknown }
        if let enabled = overrides[label] { return enabled ? .enabled : .disabled }
        guard let data = defaultsData, data.count < 65_536,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["Label"] as? String == label, let disabled = plist["Disabled"] as? NSNumber,
              CFGetTypeID(disabled) == CFBooleanGetTypeID() else { return .unknown }
        return disabled.boolValue ? .disabled : .enabled
    }
}
