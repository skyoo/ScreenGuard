import Darwin
import CryptoKit
import Foundation
import Security

struct DingTalkConfigFile: Codable {
    var enabled: Bool
    var clientID: String
    var allowedStaffIDs: [String]
    var readOnly = false

    init(enabled: Bool, clientID: String, allowedStaffIDs: [String], readOnly: Bool = false) {
        self.enabled = enabled
        self.clientID = clientID
        self.allowedStaffIDs = allowedStaffIDs
        self.readOnly = readOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        clientID = try container.decode(String.self, forKey: .clientID)
        allowedStaffIDs = try container.decode([String].self, forKey: .allowedStaffIDs)
        readOnly = try container.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case clientID = "client_id"
        case allowedStaffIDs = "allowed_staff_ids"
        case readOnly = "read_only"
    }
}

enum DingTalkConfigStore {
    private static let fileName = "dingtalk.json"

    static var fileURL: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScreenGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = chmod(directory.path, 0o700)
        return directory.appendingPathComponent(fileName)
    }

    static func load() -> DingTalkConfigFile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(DingTalkConfigFile.self, from: data)
    }

    static func save(_ config: DingTalkConfigFile) throws {
        let data = try JSONEncoder().encode(config)
        try data.write(to: fileURL, options: .atomic)
        _ = chmod(fileURL.path, 0o600)
        UserDefaults.standard.set(UUID().uuidString, forKey: NotificationChannel.dingTalk.generationKey)
    }
}

enum ScreenGuardKeychain {
    static let service = "local.skyoo.ScreenGuard.dingtalk"

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if updateStatus != errSecSuccess {
            throw KeychainError(status: updateStatus)
        }
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            "Keychain 错误（\(status)）"
        }
    }
}

enum DingTalkExecutable {
    static var url: URL? { validatedURL(in: Bundle.main) }

    static func validatedURL(in bundle: Bundle) -> URL? {
        guard bundle.bundleURL.pathExtension == "app" else { return nil }
        let root = bundle.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        let helper = root.appendingPathComponent("Contents/Helpers/ScreenGuardDingTalk")
        var info = stat()
        guard lstat(helper.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, FileManager.default.isExecutableFile(atPath: helper.path),
              helper.resolvingSymlinksInPath().path == helper.path,
              let data = try? Data(contentsOf: root.appendingPathComponent("Contents/Resources/HelperIntegrity.plist")),
              let sealed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let expected = sealed["sha256"],
              let contents = try? Data(contentsOf: helper, options: .mappedIfSafe),
              SHA256.hash(data: contents).map({ String(format: "%02x", $0) }).joined() == expected,
              validCode(root), validCode(helper) else { return nil }
        return helper
    }

    private static func validCode(_ url: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, SecCSFlags(), &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil) == errSecSuccess
    }
}
