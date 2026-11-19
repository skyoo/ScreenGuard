import SwiftUI

struct SystemSecurityView: View {
    @ObservedObject var security: SystemSecurityMonitor
    @ObservedObject var model: ScreenGuardModel
    @ObservedObject var activity: ActivityLogStore
    @State private var trustedDraft = ""
    @State private var trustedResult = ""
    @State private var startupSearch = ""

    var body: some View {
        Form {
            Section("系统防护") {
                ForEach(ProtectionCheck.allCases) { check in
                    HStack {
                        Text(check.title)
                        Spacer()
                        let status = security.protections[check.rawValue] ?? .unknown
                        Label(status.title, systemImage: status == .enabled ? "checkmark.shield" : "exclamationmark.shield")
                            .foregroundStyle(status == .enabled ? Color.green : (status == .disabled ? .orange : .secondary))
                    }
                }
                if let date = security.protectionCheckedAt {
                    Text("最近检查：\(date.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(security.isScanning ? "检查中…" : "立即检查") { security.scanNow() }
                        .disabled(security.isScanning)
                    Button("发送安全报告") { security.sendReport() }
                    Spacer()
                    Button("系统安全设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
                    }
                }
                Text("每 5 分钟检查一次；未知表示查询失败或系统返回了无法确认的结果。这里只读检查，安全设置由你在系统设置中调整。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            SecurityExpectationsView(security: security)

            Section("离开布防") {
                LabeledContent("状态", value: security.away.title)
                if let date = security.away.requestedAt {
                    LabeledContent("布防请求时间", value: date.formatted(date: .abbreviated, time: .shortened))
                }
                HStack {
                    Button("布防并锁屏") {
                        model.refreshSystemState()
                        security.arm(lock: model.systemState.lock)
                        model.lockNow()
                    }
                    .disabled(security.away.requestedAt != nil)
                    Button("仅布防") {
                        model.refreshSystemState()
                        security.arm(lock: model.systemState.lock)
                    }
                    .disabled(security.away.requestedAt != nil)
                    Button("撤防") { security.disarm() }
                        .disabled(security.away.requestedAt == nil)
                }
                Text("确认锁屏后生效，记录解锁、亮屏和外部卷挂载；亮屏可能由系统触发，卷也可能是磁盘映像。解锁不会自动撤防。应用重启后等待重新锁屏，停机期间无法监测。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("离开活动回顾") {
                if let current = security.awaySessions.current {
                    DisclosureGroup("本次离开") { Text(current.report()).font(.caption).textSelection(.enabled) }
                }
                ForEach(security.awaySessions.history.filter { $0.endedAt != nil }.prefix(10)) { period in
                    DisclosureGroup("\(period.requestedAt.formatted(date: .abbreviated, time: .shortened)) · \(period.startedAt == nil ? "未生效" : "已结束")") {
                        Text(period.report()).font(.caption).textSelection(.enabled)
                    }
                }
                if security.awaySessions.periods.isEmpty { Text("暂无离开记录").foregroundStyle(.secondary) }
                Button("刷新离开记录") { security.syncAway() }
                Text("最多保留 30 次、90 天，每次最多 200 条事件；撤防后自动生成汇总。钉钉发送“本次离开”或“上次离开”可查询。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("远程会话与网络监听") {
                if let sessions = security.remoteSessions {
                    LabeledContent("远程终端会话", value: "\(sessions.count) 个")
                    ForEach(sessions.prefix(8)) { session in
                        Text(session.summary).font(.caption).textSelection(.enabled)
                    }
                } else { LabeledContent("远程终端会话", value: "未知 · 查询失败或尚未完成") }
                if let listeners = security.listeners {
                    LabeledContent("非回环 TCP 监听", value: "\(listeners.count) 个地址/端口")
                    ForEach(listeners.prefix(20)) { listener in
                        Text(listener.summary).font(.caption).textSelection(.enabled)
                    }
                } else { LabeledContent("非回环 TCP 监听", value: "未知 · 查询失败或尚未完成") }
                if let date = security.networkCheckedAt {
                    Text("最近采样：\(date.formatted(date: .abbreviated, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("约每 30 秒采样。启动时建立基线，之后新增会话和监听会记录并提醒。登录会话记录可能滞后，短暂连接可能漏采；监听端口不代表公网可达或已发生入侵，也不能覆盖所有远程桌面软件。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("SSH 登录尝试") {
                Text(security.authenticationSummary).font(.caption).textSelection(.enabled)
                Text("约每 30 秒查询，首次补录最近 24 小时；失败、无效账号和超限会通知，历史成功记录仅补录。不会自动封禁 IP，也不会修改 SSH 配置或关闭日志隐私保护。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("本机登录与锁屏验证") {
                LabeledContent("当前会话", value: model.systemState.lockDescription)
                Text(security.localAuthenticationSummary).font(.caption).textSelection(.enabled)
                Text("识别到失败会记录并通知已启用的渠道；相同类型在 60 秒内最多提醒一次，全部已采集事件仍记入本地记录。钉钉发送“界面登录”可查询。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("SSH 会话与连接时长") {
                SSHConnectionsView(security: security)
            }

            loginRiskSection
            configurationSection
            startupSection

            Section("安全通知与记录") {
                Toggle("发送系统安全事件", isOn: $security.alertsEnabled)
                Text("发送防护状态变化、SSH 认证与风险、关键配置和自启动项变化、新增远程会话/监听，以及布防期间活动。需配置并启用至少一个通知渠道，与自动熄屏的暂停开关独立。")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("发送结果", value: security.notificationResult)
                LabeledContent("待发送", value: "\(security.pendingCount) 条")
                Text("失败后 5 分钟重试，最多保留 50 条待发事件，优先发送和保留风险与配置变化；关闭通知会清空待发队列。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(activity.securitySummary(limit: 5))
                    .font(.caption).textSelection(.enabled)
                Text("本机验证失败仅覆盖可识别的登录窗口日志，不保证记录每次密码或指纹错误。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(.top, 12)
    }

    private var loginRiskSection: some View {
        Section("登录风险分级与可信来源") {
            Text("警告：同一 IP 在 5 分钟内 ≥5 条失败、无效账号或超限记录；同来源每 5 分钟最多一次。\n高风险：同一 IP、同一账号在 10 分钟内 ≥3 条失败/拒绝，随后认证成功。\n关注：首次观察到某来源认证成功；首次查询建立来源基线，历史成功不作为新来源提醒。")
                .font(.caption)
            ScreenGuardTextInput("可信 IP，用空格、逗号或换行分隔", text: $trustedDraft, axis: .vertical)
                .lineLimit(2...4)
            HStack {
                Button("保存可信来源") {
                    if let error = security.saveTrustedSSHAddresses(trustedDraft) { trustedResult = error }
                    else { trustedDraft = security.trustedSSHAddresses.joined(separator: "\n"); trustedResult = "已保存" }
                }
                Text(trustedResult).font(.caption).foregroundStyle(.secondary)
            }
            Text("仅接受完整 IPv4/IPv6，最多 128 个；只减少常规成功和新来源提醒，连续失败或失败后成功仍会告警。来源隐藏时无法关联；同一连接可能产生多条记录。规则是核查线索，不能确认入侵。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { trustedDraft = security.trustedSSHAddresses.joined(separator: "\n") }
    }

    private var configurationSection: some View {
        Section("关键安全配置变更") {
            Text(security.configurationSummary).font(.caption).textSelection(.enabled)
            DisclosureGroup("查看可读配置摘要") {
                ForEach(security.configurationObservations.filter { $0.area == .critical }, id: \.id) { observation in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(observation.title).font(.caption.bold())
                        if let entries = observation.entries {
                            if entries.isEmpty { Text("未发现监测目标文件").font(.caption).foregroundStyle(.secondary) }
                            ForEach(entries.values.sorted { $0.id < $1.id }) { entry in
                                Text("\(entry.id)\n\(entry.summary) · 摘要 \(entry.fingerprint.prefix(10))")
                                    .font(.caption).textSelection(.enabled)
                            }
                        } else { Text("未知：读取失败或采样不完整").font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
            Text("约每 60 秒采样；首次建立基线，重启后继续比较新增、删除、内容和权限变化。仅保存摘要与必要元数据。变化时间表示观察时间，短暂改动可能漏采。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var startupSection: some View {
        Section("自启动与后台任务清单") {
            ScreenGuardSearchInput("筛选路径、名称或程序", text: $startupSearch)
            let items = security.startupItems.filter { startupSearch.isEmpty || ($0.id + " " + $0.summary).localizedCaseInsensitiveContains(startupSearch) }
            Text("可读范围共 \(security.startupItems.count) 项，匹配 \(items.count) 项，最多显示前 100 项")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(items.prefix(100)) { entry in
                DisclosureGroup(URL(fileURLWithPath: entry.id).lastPathComponent) {
                    Text("\(entry.id)\n\(entry.summary)").font(.caption).textSelection(.enabled)
                    if let signature = security.startupSignatures[entry.id] {
                        Text(signature).font(.caption).textSelection(.enabled)
                    }
                    Button("检查程序签名") { security.checkSignature(entry) }
                        .disabled(entry.program == nil || security.startupSignatures[entry.id] == "检查中…")
                }
            }
            Text("清单来自指定目录中的 plist，展示程序路径、RunAtLoad 和 KeepAlive；存在配置不代表任务已运行。签名按需只读检查，仅针对程序路径，不能证明脚本参数或程序行为安全。符号链接目标不读取，现代登录项与全部持久化机制未覆盖。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
