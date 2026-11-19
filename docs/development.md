# 开发说明

[返回首页](../README.md) · [发布与回滚](operations.md) · [安全边界](security.md#命令安全和隐私) · [版本记录](../CHANGELOG.md)

## 结构与数据流

```mermaid
flowchart LR
    User[本机用户] --> UI[Swift 菜单栏与设置]
    UI --> Model[ScreenGuardModel]
    Model --> State[屏幕与空闲状态]
    Model --> Actions[固定熄屏和锁屏操作]
    Model --> Stores[使用统计与时间线]
    Model --> Security[SystemSecurityMonitor]
    Security --> Readers[后台只读扫描]
    Readers --> Baselines[配置与 SSH 风险基线]
    Security --> Notification[NotificationDispatcher]
    DingTalk[钉钉/飞书/企微/Telegram 单聊] --> Stream[Go 各平台接收器]
    Stream --> Policy[白名单、去重、限流、只读]
    Policy --> Socket[同用户 Unix Socket]
    Socket --> Model
    Model --> Notification
    Notification --> Sender[Go 钉钉单次通知]
    Notification --> Robots[Swift HTTPS 企业微信/飞书/Telegram]
    Sender --> API[钉钉 OpenAPI]
```

Swift 应用负责用户状态、策略、Keychain、持久化和本机动作；Go 辅助进程负责各平台收信、命令路由、会话回复和钉钉主动消息发送。密钥由主应用通过匿名管道提供，辅助进程不自行从配置文件读取密钥。应用退出后不能将辅助进程视作独立远程服务。

## 代码入口

| 模块 | 文件 |
| --- | --- |
| 应用启动/退出通知 | [ScreenGuardApp.swift](../Sources/ScreenGuard/ScreenGuardApp.swift)、[ScreenGuardApplicationDelegate.swift](../Sources/ScreenGuard/ScreenGuardApplicationDelegate.swift) |
| 策略、轮询、命令和辅助进程恢复 | [ScreenGuardModel.swift](../Sources/ScreenGuard/ScreenGuardModel.swift) |
| 菜单和设置 | [ScreenGuardMenu.swift](../Sources/ScreenGuard/ScreenGuardMenu.swift)、[ScreenGuardSettings.swift](../Sources/ScreenGuard/ScreenGuardSettings.swift) |
| 屏幕与锁屏状态 | [SystemStateReader.swift](../Sources/ScreenGuard/SystemStateReader.swift) |
| 固定系统动作 | [PowerService.swift](../Sources/ScreenGuard/PowerService.swift)、[LockService.swift](../Sources/ScreenGuard/LockService.swift) |
| 屏幕通知合并 | [ScreenStatusChangeTracker.swift](../Sources/ScreenGuard/ScreenStatusChangeTracker.swift)、[SecurityNotificationFormatter.swift](../Sources/ScreenGuard/SecurityNotificationFormatter.swift) |
| 暂停状态机 | [MonitoringPauseController.swift](../Sources/ScreenGuard/MonitoringPauseController.swift) |
| 自动操作的保持亮屏保护 | [IdleDisplaySleepGuard.swift](../Sources/ScreenGuard/IdleDisplaySleepGuard.swift)，通过 `IOPMCopyAssertionsByProcess` 只读请求类型／级别与所属进程，精确关联应用；独立后台查询与 10 秒新鲜度、30 秒未知上限 |
| 应用保护规则与设置 | [DisplaySleepProtectionRules.swift](../Sources/ScreenGuard/DisplaySleepProtectionRules.swift)、[DisplaySleepProtectionSettings.swift](../Sources/ScreenGuard/DisplaySleepProtectionSettings.swift)，UserDefaults 中保存应用标识／名称及后台许可 |
| 锁屏后熄屏期限 | [LockedDisplaySleepPolicy.swift](../Sources/ScreenGuard/LockedDisplaySleepPolicy.swift)，独立于 HID 和应用请求的亮屏计时，真实唤醒重新计时，失败重试间隔 30 秒 |
| 离开活动回顾 | [AwaySessionTracker.swift](../Sources/ScreenGuard/AwaySessionTracker.swift) |
| 通知路由与场景 | [OutboundNotification.swift](../Sources/ScreenGuard/OutboundNotification.swift)、[NotificationChannels.swift](../Sources/ScreenGuard/NotificationChannels.swift)、[NotificationPolicy.swift](../Sources/ScreenGuard/NotificationPolicy.swift) |
| 应用时长与趋势 | [AppUsageStore.swift](../Sources/ScreenGuard/AppUsageStore.swift)、[AppUsageStatisticsView.swift](../Sources/ScreenGuard/AppUsageStatisticsView.swift) |
| SSH 面板、筛选和 CSV | [SSHConnectionsView.swift](../Sources/ScreenGuard/SSHConnectionsView.swift)、[HistoryExport.swift](../Sources/ScreenGuard/HistoryExport.swift) |
| 配置期望与实际比较 | [SecurityExpectations.swift](../Sources/ScreenGuard/SecurityExpectations.swift)、[SecurityExpectationsView.swift](../Sources/ScreenGuard/SecurityExpectationsView.swift) |
| SSH 周期统计 | [SSHUsageStatistics.swift](../Sources/ScreenGuard/SSHUsageStatistics.swift)、[SSHUsageStatisticsView.swift](../Sources/ScreenGuard/SSHUsageStatisticsView.swift) |
| 设备采集与差异 | [DeviceState.swift](../Sources/ScreenGuard/DeviceState.swift)、[DeviceStateMonitor.swift](../Sources/ScreenGuard/DeviceStateMonitor.swift) |
| 多平台私信 | [RemoteControlStore.swift](../Sources/ScreenGuard/RemoteControlStore.swift)、[RemoteControlRuntime.swift](../Sources/ScreenGuard/RemoteControlRuntime.swift)、`cmd/screenguard-dingtalk/remote*.go` |
| 使用统计、定时报告 | [UsageStore.swift](../Sources/ScreenGuard/UsageStore.swift)、[ReportScheduler.swift](../Sources/ScreenGuard/ReportScheduler.swift) |
| 时间线/审计 | [ActivityLogStore.swift](../Sources/ScreenGuard/ActivityLogStore.swift) |
| 安全扫描与通知队列 | [SystemSecurityMonitor.swift](../Sources/ScreenGuard/SystemSecurityMonitor.swift)、[SystemSecurityReader.swift](../Sources/ScreenGuard/SystemSecurityReader.swift) |
| SSH 认证/风险 | [SSHAuthenticationReader.swift](../Sources/ScreenGuard/SSHAuthenticationReader.swift)、[SSHRiskAnalyzer.swift](../Sources/ScreenGuard/SSHRiskAnalyzer.swift) |
| 本机界面失败 | [LocalAuthenticationReader.swift](../Sources/ScreenGuard/LocalAuthenticationReader.swift) |
| SSH 连接时长 | [SSHConnectionTracker.swift](../Sources/ScreenGuard/SSHConnectionTracker.swift) |
| 配置/自启动基线 | [SecurityConfigurationReader.swift](../Sources/ScreenGuard/SecurityConfigurationReader.swift)、[SystemSecurityView.swift](../Sources/ScreenGuard/SystemSecurityView.swift) |
| 钉钉配置与主动发送 | [DingTalkSupport.swift](../Sources/ScreenGuard/DingTalkSupport.swift)、[DingTalkNotification.swift](../Sources/ScreenGuard/DingTalkNotification.swift) |
| 连接健康/重试 | [DingTalkHealth.swift](../Sources/ScreenGuard/DingTalkHealth.swift)、[DingTalkRetryPolicy.swift](../Sources/ScreenGuard/DingTalkRetryPolicy.swift) |
| 本机命令服务 | [LocalCommandServer.swift](../Sources/ScreenGuard/LocalCommandServer.swift) |
| Go 收信/命令/回复 | [main.go](../cmd/screenguard-dingtalk/main.go) |
| Go 限流外的去重/只读策略 | [security.go](../cmd/screenguard-dingtalk/security.go) |
| Go 主动消息模板/API | [notify.go](../cmd/screenguard-dingtalk/notify.go) |

## 构建与验证

```bash
swift build
swift test
go test -race ./...
git diff --check
plutil -lint Info.plist
```

`swift test` 使用 Swift Testing，需匹配的较新工具链。0.12.0 已验证 141 项 Swift 测试，新增通知取消、单实例／慢请求、HID 未知及辅助进程完整性测试；数量是该版本记录，不是今后固定的验收目标。Go 测试覆盖命令解析、只读限制、限流、持久化去重、回复错误和主动通知模板等。

发布编译使用 [build-app.sh](../build-app.sh)，已有完整签名应用通过 [package-app.sh](../package-app.sh) 生成 DMG／ZIP／SHA-256，详见 [运维流程](operations.md#构建与打包)。单独 `swift build` 不会生成包含资源/辅助进程的完整安装包。开发时不要同时运行生产包和源码主程序：它们默认使用相同用户数据、Socket 和机器人配置。

测试安全规则应使用独立 UserDefaults suite、临时文件和注入的通知发送函数。不要把合成的攻击、锁屏或配置变化当真实事件发送到已配置的机器人；不要修改本机 SSH/管理员组来验证检测逻辑。

## 本地命令桥

路径：`~/Library/Application Support/ScreenGuard/command.sock`。协议是 UTF-8 一行命令，以 LF 结束，服务端返回 UTF-8 文本并关闭连接。请求在 1,024 字节读取上限内必须带换行；客户端/服务端读写均有超时，Go 回复读取上限 16 KiB。

| 类型 | 内部命令 |
| --- | --- |
| 只读查询 | `status`、`report daily`、`report weekly`、`report monthly`、`apps daily`、`apps weekly`、`apps monthly`、`audit`、`security`、`security events`、`security logins`、`security local-logins`、`security connections`、`guard report`、`guard last` |
| 控制 | `sleep`、`lock`、`lock_sleep`、`pause`、`pause for N`、`pause until HH:mm`、`resume`、`threshold N`、`guard arm`、`guard disarm` |

`help`、`report` 提示由 Go 路由直接回复，不是本地命令。中文命令的完整映射见 [命令表](dingtalk.md#命令表)，新开发应优先使用规范化英文内部命令。

下面仅查询本机状态，不执行控制动作，也不打印配置或密钥。需要 Python 3：

```python
from pathlib import Path
import socket

path = Path.home() / "Library/Application Support/ScreenGuard/command.sock"
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
    connection.settimeout(3)
    connection.connect(str(path))
    connection.sendall(b"status\n")
    response = bytearray()
    while True:
        chunk = connection.recv(4096)
        if not chunk:
            break
        response.extend(chunk)
        if len(response) > 16 * 1024:
            raise ValueError("response too large")
print(response.decode("utf-8"))
```

命令桥通过对端 UID 限制为同一用户，不是 TCP 服务，也不是对同用户恶意程序的隔离。只读模式同时在 Go 路由和 Swift 命令处理处限制控制请求。

## 修改时保持的约束

- 未知状态保留为未知；首次观察不伪造登录/解锁。扫描失败不能等同于文件删除或认证零记录。
- 显示器状态、锁屏状态和图形会话是否切入各自独立；锁屏动作返回成功不替代系统状态确认。
- 屏幕亮起/解锁合并窗口从首次亮屏观察起算；时间线照常记录中间事件，布防亮屏/解锁也共用此合并流程。
- `ActivityKind` 和待发通知是持久化格式。新增字段应考虑旧数据缺省值，新增枚举值要考虑旧版本无法解码的回滚影响。
- 事件按发生时间排序；历史补录、报告周期与发送时间分开。手动报告使用当前周期，定时报告使用上一完整周期。
- 认证关联只使用可信系统进程的明确结果，保留来源隐藏/不完整的覆盖限制；不采集身份凭据。
- 固定参数运行系统命令，不把远程文本交给 Shell。处理前检查白名单、去重和限流；验证 HTTP/API 回复状态后才增加成功计数。
- 应用时长默认关闭，只读取前台应用标识与名称，排除/未知/非互动状态不记时，睡眠和重启不补算。
- 安全期望只影响比较结果，不修改系统服务和锁屏设置；未知不当作符合。
- 长连接提醒需新鲜在线采样，提醒标记跨重启保存；CSV 只导出当前筛选，外部文本避免表格公式注入。
- 密钥不进入命令行、环境变量、JSON 配置、日志、测试快照或文档示例。
- `events.json` 读取失败时保留原文件；安全告警发送成功后才移除对应队列条目。

## 发布核对

发布行为变更时，同步 `Info.plist` 中的版本/构建号、[CHANGELOG](../CHANGELOG.md)、受影响的使用说明和必要测试。不要在 README 写入当前机器的实时登录来源、Staff ID、凭据或部署备份内容。

核对应用包含辅助进程和资源、签名有效、ZIP 可解压及哈希匹配，再正常退出旧版并安装。保留可回滚应用和私人数据备份，部署后分别验证本机状态、Stream 连接和主动通知。文档修订本身无需提升应用版本或重新部署二进制。

0.11.0 新增隔离测试覆盖 SSH 周期裁剪／并发累计、设备基线／未知／滞回、接收与推送开关独立、凭据保存失败、私信发送者／时间／只读／持久去重、平台解析和本地模拟 HTTP；自动测试不向生产机器人发送合成消息。私信桥增加 `remote <platform> <固定命令>`，父应用再按已保存的平台开关和只读策略校验。
