import Combine
import Foundation

struct DisplaySleepApplicationRule: Codable, Equatable, Identifiable {
    let bundleID: String
    let name: String
    var allowBackground = false
    var id: String { bundleID }

    var valid: Bool {
        !bundleID.isEmpty && bundleID.count <= 255 && bundleID.contains(".") &&
        bundleID.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_").contains($0) } &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 120 &&
        name.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

@MainActor
final class DisplaySleepProtectionRules: ObservableObject {
    static let key = "screenGuard.displaySleep.applications"
    static let standardApplications = [
        DisplaySleepApplicationRule(bundleID: "com.colliderli.iina", name: "IINA"),
        DisplaySleepApplicationRule(bundleID: "org.videolan.vlc", name: "VLC"),
        DisplaySleepApplicationRule(bundleID: "com.apple.QuickTimePlayerX", name: "QuickTime Player"),
        DisplaySleepApplicationRule(bundleID: "com.apple.Safari", name: "Safari"),
        DisplaySleepApplicationRule(bundleID: "com.google.Chrome", name: "Google Chrome"),
        DisplaySleepApplicationRule(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        DisplaySleepApplicationRule(bundleID: "org.mozilla.firefox", name: "Firefox"),
        DisplaySleepApplicationRule(bundleID: "com.brave.Browser", name: "Brave"),
        DisplaySleepApplicationRule(bundleID: "company.thebrowser.Browser", name: "Arc")
    ]
    @Published private(set) var applications: [DisplaySleepApplicationRule]
    @Published private(set) var loadError: String?
    var onChange: (() -> Void)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.key) == nil {
            applications = Self.standardApplications
        } else if let data = defaults.data(forKey: Self.key), data.count <= 65_536,
                  let decoded = try? JSONDecoder().decode([DisplaySleepApplicationRule].self, from: data),
                  decoded.count <= 64, decoded.allSatisfy(\.valid), Set(decoded.map(\.bundleID)).count == decoded.count {
            applications = decoded
        } else {
            applications = []
            loadError = "保持亮屏应用规则读取失败，已保留原配置；请重新添加应用。"
        }
    }

    @discardableResult
    func add(bundleID: String, name: String) -> Bool {
        guard !applications.contains(where: { $0.bundleID == bundleID }) else { return true }
        let rule = DisplaySleepApplicationRule(bundleID: bundleID, name: name)
        guard rule.valid, applications.count < 64 else { return false }
        applications.append(rule); persist(); return true
    }

    func setBackground(_ allowed: Bool, for bundleID: String) {
        guard let index = applications.firstIndex(where: { $0.bundleID == bundleID }), applications[index].allowBackground != allowed else { return }
        applications[index].allowBackground = allowed; persist()
    }

    func remove(_ bundleID: String) {
        guard applications.contains(where: { $0.bundleID == bundleID }) else { return }
        applications.removeAll { $0.bundleID == bundleID }; persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(applications) else { return }
        defaults.set(data, forKey: Self.key); loadError = nil; onChange?()
    }
}
