import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DisplaySleepProtectionSettings: View {
    @ObservedObject var model: ScreenGuardModel
    @ObservedObject var rules: DisplaySleepProtectionRules
    @State private var result: String?

    var body: some View {
        Section("视频与演示保护") {
            Toggle("启用指定应用的保持亮屏保护", isOn: $model.respectDisplaySleepRequests)
            Text(model.displaySleepProtection.description).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("受保护应用（\(rules.applications.count)）") {
                ForEach(rules.applications) { rule in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rule.name)
                            Text(rule.bundleID).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Toggle("后台保护", isOn: Binding(get: { rule.allowBackground }, set: { rules.setBackground($0, for: rule.bundleID) }))
                            .toggleStyle(.switch).controlSize(.small)
                            .accessibilityLabel("\(rule.name) 后台保护")
                        Button { rules.remove(rule.bundleID) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("移除 \(rule.name)")
                            .accessibilityLabel("移除 \(rule.name)")
                    }
                    .padding(.vertical, 3)
                }
                if rules.applications.isEmpty { Text("尚未添加应用，自动控制按空闲策略执行。").foregroundStyle(.secondary) }
                Button("添加应用…", action: addApplication)
            }
            .disabled(!model.respectDisplaySleepRequests)
            if let error = rules.loadError { Text(error).font(.caption).foregroundStyle(.orange) }
            if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
            Text("默认只接受列表中前台应用的保持亮屏请求；画中画或副屏播放可单独开启后台保护。应用移到后台或请求结束后重新等待空闲阈值，锁屏后不阻止自动熄屏。")
                .font(.caption).foregroundStyle(.secondary)
            Text("这不是播放检测，浏览器也可能长期请求亮屏。未提交请求或无法归属到应用时，可使用定时暂停。手动／远程操作和系统锁屏策略仍生效。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func addApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择允许保持亮屏的应用"
        panel.prompt = "添加"
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url, url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        let rawName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
        let name = NotificationText.singleLine(rawName, limit: 120)
        if rules.applications.contains(where: { $0.bundleID == id }) { result = "\(name) 已在列表中"; return }
        result = rules.add(bundleID: id, name: name) ? "已添加 \(name)，默认仅前台保护" : "无法添加：应用标识无效或列表已达到 64 项上限"
    }
}
