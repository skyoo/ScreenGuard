# ScreenGuard 安全审查 · 2026-11-18

[返回首页](../README.md) · [安全能力与隐私](security.md)

审查对象为 0.11.3（build 26），源码基线 `98ea0b6`，包含 Swift 主程序、Go 接收器、通知和发布脚本，以及现有应用包中的 Go 辅助进程。初审采用代码审查、隔离复现和公开漏洞库核对；以下发现描述 0.11.3 的原始行为，修复状态见下表。没有发现可直接从普通私信执行任意 Shell 的入口，也没有据此证明整个应用安全。

P1 表示建议优先修复，P2 表示随后处理的安全／可用性问题。下面区分远程消息、平台回调、本机同用户进程等触发条件，不把同用户访问等同于互联网越权。

## 0.12.0 修复状态

| 项目 | 修复与验证 |
| --- | --- |
| SG-01 | 钉钉校验发送时间、启动时间、未来偏差及回复凭证有效期；主程序再次核对钉钉开关／只读策略；旧消息、缺少时间和失效凭证回归通过 |
| SG-02 | 使用 Go 1.27.4、WebSocket 1.5.3 重新构建；govulncheck v1.10.0 源码扫描 findings 为 0，数据库更新时间 2026-11-11 |
| SG-03 | 非白名单／超额消息不回复；飞书、企微在入队前检查，未授权账号不占用授权账号限流表；洪泛隔离测试通过 |
| SG-04 | 每段提交前及限速等待后核对渠道、目标及配置代次；关闭、换目标、关闭再开启均取消旧任务；回归通过 |
| SG-05 | 使用 IOKit 直接读取 HID，不启动 ioreg、不等待子进程；失败显示未知，锁屏后熄屏先独立检查；有效零值与失败区分测试通过 |
| SG-06 | 仅运行包内辅助进程，运行前验证主包／辅助进程签名和资源封存的 SHA-256；移除工作目录回退；签名夹具及替换／缺失／链接拒绝测试通过 |
| SG-07 | 数据及机器人初始化前取得每用户独占锁；服务拒绝抢占活跃 Socket，仅清理本实例节点；独占、释放、链接及慢请求截止测试通过 |

另外收窄钉钉回复为官方 HTTPS 会话端点并禁止重定向；本机慢请求增加三秒总截止时间。现有钉钉群聊功能继续保留，同 UID 命令桥仍属于本机信任范围。临时签名与未公证的分发边界也仍然存在；本版不承诺抵抗同用户替换整个应用包。漏洞扫描 findings 为零只代表当前数据库和扫描范围内没有匹配结果。

## 发现与建议

### SG-01 · P1：钉钉控制消息缺少发送时间校验

位置：[main.go](../cmd/screenguard-dingtalk/main.go)，`commandRouter.handle`；[security.go](../cmd/screenguard-dingtalk/security.go)，`replayGuard.remember`。

白名单检查之后仅按 MsgId 去重，没有检查回调中的 `CreateAt`、接收器启动时间或会话 Webhook 过期时间。去重保留 24 小时，不能代替消息新鲜度检查。隔离复现中，一条 25 小时前发出的白名单账号“暂停”消息，仍被转发至模拟本机服务；没有执行真实暂停。

影响：平台重投、离线排队或过期 MsgId 再次进入回调时，旧的暂停、锁屏、阈值或布防指令可能在用户当前没有操作意图的情况下执行。该问题不绕过 Staff ID 白名单；是否实际重投仍取决于平台投递行为。

建议：钉钉与其他接收器统一执行启动时间、最大消息年龄及未来时间容差检查；控制命令缺少有效发送时间时拒绝。保留跨重启去重并将消息年龄与去重分开测试。主程序同时核对当前控制开关，避免停用前的在途请求继续执行。

### SG-02 · P1：发布包仍使用缺少安全补丁的 Go 工具链

位置：[go.mod](../go.mod)、[build-dingtalk.sh](../build-dingtalk.sh)，以及应用包的 `Contents/Helpers/ScreenGuardDingTalk`。

`go version -m` 确认已打包辅助进程由 **Go 1.25.0** 构建，包含 `gorilla/websocket v1.5.0`。Go 标准库静态链接在辅助进程内，仅升级电脑上的 Go 不会修复已安装包。

以官方 `govulncheck v1.1.4` 扫描，数据库更新时间为 2026-11-11。二进制版本匹配得到 60 个不同公告，源码分析得到 36 个静态调用路径候选。它们包含平台、协议和动态接口分析造成的宽泛匹配，**不能解释为 60 或 36 个已证实可利用漏洞**。本项目不提供 HTTP 网络服务，因此 HTTP 服务端漏洞也不能直接照搬到本产品。

需要优先处理的具体例子是 [GO-2026-4918 / CVE-2026-33814](https://pkg.go.dev/vuln/GO-2026-4918)：HTTP/2 客户端收到特定非法 SETTINGS 帧可能陷入循环；源码存在 `main → StreamClient.Start → GetConnectionEndpoint → http.Client.Do` 调用链。仍需恶意或受控的 HTTP/2 对端等协议条件，不等于普通聊天消息能触发。

WebSocket 库还匹配 [GO-2026-6278](https://pkg.go.dev/vuln/GO-2026-6278)，公告标记 **Unreviewed**，涉及掩码随机数、修复版本 v1.5.3；应升级并回归验证，不把该条当作已确认的远程接管。工具链推荐使用审查日仍受支持的最新安全补丁版本，例如 **Go 1.27.4 或 1.26.11**，版本依据 [Go 官方发布记录](https://go.dev/doc/devel/release)。

建议：升级工具链及受影响依赖，重新构建全部辅助进程、签名并重做安装包；加入源码漏洞扫描及发布包 SBOM 校验，明确记录辅助进程的源码提交和构建版本。现有二进制带 `vcs.modified=true`，需要以构建清单和哈希关联来源，不能只依赖嵌入的 Git 提交。

### SG-03 · P2：限流消息仍逐条回复，可能堵住接收队列

位置：[remote.go](../cmd/screenguard-dingtalk/remote.go)，`remoteCommandRouter.process`、`receiveTelegram`、`remoteQueue`；[remote_feishu.go](../cmd/screenguard-dingtalk/remote_feishu.go)、[remote_wecom.go](../cmd/screenguard-dingtalk/remote_wecom.go) 的工作队列。

两秒限流命中后仍返回“操作太频繁”，由平台工作线程实际发出回复。隔离复现中，同一非白名单账号连续 100 条消息全部产生回复文本。Telegram 串行处理回复，飞书／企微则使用 32 项队列；回复等待网络或确认会占用工作线程，队列满时消息还可能被丢弃。

影响：能向机器人发私聊的非白名单用户虽然无法执行命令，仍可能消耗发送配额、延迟或挤掉授权用户的指令。是否持续阻断取决于平台频控和网络时延。

建议：限流和重复的拒绝提示按账号冷却并静默丢弃超额消息；未授权用户尽早过滤；控制命令与拒绝回复分离预算，给每个接收器设置全局速率和队列上限。审计也应聚合，避免拒绝事件挤占有效记录。

### SG-04 · P2：关闭通知后，已开始的分段报告继续使用旧目标

位置：[OutboundNotification.swift](../Sources/ScreenGuard/OutboundNotification.swift)，`NotificationDispatcher.send`、`sendParts`；[NotificationChannels.swift](../Sources/ScreenGuard/NotificationChannels.swift)，`RobotNotificationTransport.send`。

发送开始时截取目标及凭据，后续分段和限速等待结束时不重新检查该渠道是否启用，也没有配置代次取消机制。使用真实 Dispatcher 和模拟发送器复现：第一段后禁用目标，剩余三段仍继续提交，合计四段。

影响：用户关闭渠道或更换接收目标后，尚未发出的系统安全详情、登录来源和使用报告仍可能继续发往旧目标。已经交给平台的消息无法撤回，问题在于尚未提交的后续段落。

建议：每段提交前及限速等待后校验渠道开关、目标指纹和配置代次；变更时取消未提交任务，并避免把取消误记为成功或无限重试。加入“第一段完成后关闭渠道／更换接收目标”的回归测试。

### SG-05 · P2：键鼠空闲读取失败被当成刚有操作，且可能阻塞主线程

位置：[ScreenGuardModel.swift](../Sources/ScreenGuard/ScreenGuardModel.swift)，`HIDIdleReader.secondsSinceUserInput`、`refreshUsageSample`、`pollIdleState`。

`ioreg` 查询同步运行在主线程，读取和等待没有总截止时间；输出缺少字段、解析失败或进程启动失败都返回 `0`。`refreshUsageSample` 又在锁屏后熄屏计时之前执行。

影响：持续读取失败会让未锁屏时的自动控制不断认为空闲为零；查询卡住则会延迟整个轮询，包括独立的锁屏后熄屏检查。这是静态确认的故障处理缺陷，本次未人为挂起系统命令或实际触发屏幕动作。

建议：优先使用直接读取 HID 空闲数据的系统 API，或改为有总截止时间的后台读取；把“未知”和真实零值分开显示，并明确降级策略。锁屏后熄屏检查应在不依赖 HID 读取完成的路径上运行。

### SG-06 · P2：敏感凭据会交给仅检查可执行位的辅助进程

位置：[DingTalkSupport.swift](../Sources/ScreenGuard/DingTalkSupport.swift)，`DingTalkExecutable.url`；[ScreenGuardModel.swift](../Sources/ScreenGuard/ScreenGuardModel.swift) 和 [RemoteControlRuntime.swift](../Sources/ScreenGuard/RemoteControlRuntime.swift) 中的进程启动／stdin 写入。

主程序寻找辅助进程时只检查文件是否可执行，最后还允许当前工作目录下的同名文件；启动前没有验证辅助进程签名或与主包的归属。随后会把 Keychain 读取的密钥通过 stdin 提供给该进程。

影响需要本机前提：辅助进程可被替换，或者包内辅助进程缺失且工作目录可被攻击者放入同名文件。网络私信本身不能控制该路径。满足前提时，攻击者程序可获得主程序交付的密钥；当前包的临时签名也不提供稳定发布者身份。

建议：发布版仅使用包内固定路径，缺失／验证失败即停止；验证签名有效性和预期签名归属，移除工作目录回退。源码开发回退必须显式开启且不得默认接触生产凭据。对外分发使用稳定证书和公证，临时签名继续作为明确的本机例外。

### SG-07 · P2：没有单实例锁，第二个副本会抢占命令 Socket

位置：[LocalCommandServer.swift](../Sources/ScreenGuard/LocalCommandServer.swift)，`listen`、`stop`；[ScreenGuardApp.swift](../Sources/ScreenGuard/ScreenGuardApp.swift) 的启动流程。

启动前直接 `unlink(command.sock)`，没有先获得进程级独占锁或确认是否存在活跃服务器；不同路径副本共用同一目录和历史文件。旧实例退出时也会无条件删除同一 Socket 路径。

影响：用户误开 DMG／Applications／仓库中的第二个副本时，新实例可接走命令，旧实例退出又可能删除新实例的 Socket；多个实例还可能覆盖统计和去重状态。这是本机并发和可用性问题，不是互联网无需认证接管。此次仅静态审查，没有启动第二个生产实例。

建议：初始化数据存储和机器人前取得每用户独占锁；活跃实例存在时直接退出或激活已有实例；持有锁的实例才能创建／清理 Socket，且清理时核对本实例创建的节点。

## 需要保留的边界与后续加固

- **钉钉群聊是现有功能。** 已验证群回调也会执行白名单账号的命令，并将结果回复原会话；[钉钉文档](dingtalk.md) 明确允许群内 @。因此本报告不把它算作身份绕过，但系统安全详情可能被同群的非白名单成员看到。建议默认只允许私聊，群聊查询及控制分别显式启用。
- **钉钉回复 URL 需要收窄。** `replyText` 接受回调提供的任意 HTTP／HTTPS 地址并允许默认重定向。隔离测试确认明文 HTTP 及跨主机 307 会收到回复正文。但 URL 来自钉钉的认证连接，尚未证明普通聊天发送者能控制它，因此不定性为已证实的匿名 SSRF。建议官方 HTTPS 域名／路径白名单、禁止重定向；钉钉主动推送的 Go HTTP 客户端也应统一禁止重定向。
- **Socket 的信任边界是当前 UID。** `0600`、目录 `0700` 和 `getpeereid` 能拦截其他普通系统用户，但同一 UID 的进程可直接调用；文本中的 `remote telegram` 不证明平台身份，审计来源可被同用户程序仿造。当前文档没有承诺防同用户篡改。若要把它作为真正的本机安全边界，需要额外的能力令牌／进程身份绑定和结构化审计。
- **本机读取超时不是总超时。** Socket 逐字节读取，每次 `read` 的超时为三秒；同 UID 慢速客户端只要间隔不足三秒即可长时间占用唯一服务队列。建议绝对请求截止时间与有界并发。本次没有在生产 Socket 上进行阻塞测试。
- **防护能力仍是观察。** 登录失败日志可能缺失、系统命令可能不可读、配置基线可被同 UID 修改；不能将“零记录”理解为零攻击，也不能将本工具当作独立的 EDR、防篡改审计或系统级强制锁屏服务。

## 验证记录与修复顺序

现有 `go test -race ./...` 通过。独立 Go 副本复现了旧钉钉消息执行、群聊行为、回复 URL／重定向和拒绝消息逐条回复；独立 Swift 副本复现了关闭渠道后的分段继续发送。所有控制请求终止在临时模拟 Socket，发送器仅使用本机测试服务或闭包；没有使用生产 Keychain、没有向真实机器人投递合成消息。

本机证据保存在 Git 忽略的 `.build/`：

```text
security-review-20261118-go-tests.log
security-review-20261118-probes.log
security-review-20261118-swift-probes.log
security-review-20261118-vulns.jsonl
security-review-20261118-modules.jsonl
security-review-20261118-source-vulns.jsonl
security-review-20261118-source-summary.json
security-review-20261118/probe/
security-review-20261118/swift-probe/
```

建议先修 SG-01／SG-02，再修 SG-03／SG-04／SG-05，随后补齐辅助进程信任和单实例保护。每项修复应加入拒绝场景测试；重新构建后再次检查包内辅助进程的工具链、依赖、签名和哈希，再生成新版本安装包。修复必须使用 0.12.0 或之后的新构建；旧安装包不会因为更新本文而获得修复。
