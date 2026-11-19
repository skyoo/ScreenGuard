# 升级、备份与回滚

[返回首页](../README.md) · [安装与权限](getting-started.md) · [排障](troubleshooting.md) · [开发说明](development.md)

以下命令在仓库根目录执行，使用当前图形登录用户，不使用 `sudo`。本文是操作说明；阅读或更新文档不会自动执行部署。

## 数据位置与保留

| 数据 | 位置 | 内容及保留 |
| --- | --- | --- |
| 机器人配置 | `~/Library/Application Support/ScreenGuard/dingtalk.json` | Client ID、开关、Staff ID 白名单、只读模式；没有 Client Secret |
| 使用统计 | 同目录 `usage.json` | 每天/每小时互动、亮屏、监测和操作计数；当前无自动天数清理 |
| 每应用时长 | 同目录 `app-usage.json` | 默认关闭的前台应用互动，最近 90 个自然日；读取损坏时保留原文件停止覆盖 |
| 时间线/审计 | 同目录 `events.json` | 全类别合计最近 90 天、最多 2,000 条；按最新事件裁剪 |
| 消息去重 | 同目录 `replay.json` | 原始 MsgId 的 SHA-256 摘要和时间，24 小时、最多 10,000 条未过期记录 |
| 新平台消息去重 | 同目录 `remote-replay-<机器人摘要>.json` | 各接收器独立消息摘要，24 小时、最多 10,000 条；升级备份需一并保存 |
| 命令桥 | 同目录 `command.sock` | 运行时 Unix Socket，不能作为数据文件备份/恢复 |
| 单实例锁 | 同目录 `instance.lock` | 0.12.0 起由进程持有独占锁；文件可在退出后保留，不备份／恢复或在运行时删除 |
| 应用偏好 | UserDefaults 域 `local.skyoo.ScreenGuard` | 自动策略、报告开关/发送标记、健康元数据、安全基线、SSH 缓存/可信来源/连接时长、本机界面失败缓存、待发安全队列、布防请求、离开回顾、通知场景规则/渠道开关/发送摘要、定时暂停截止时间、SSH 长连接提醒去重、期望状态与读取基线、应用采集与排除开关、设备采集／通知阈值、各平台私信开关／只读／白名单 |
| 机器人密钥 | Keychain 服务 `local.skyoo.ScreenGuard.dingtalk`，账号 `client-secret` 和 `notification-weCom` / `notification-feishu` / `notification-telegram`，以及 `remote-weCom` / `remote-feishu` / `remote-telegram` | 不包含在 JSON 或普通文件备份中 |
| 登录启动项 | `~/Library/LaunchAgents/local.skyoo.ScreenGuard.plist` | 当前安装的可执行文件路径 |
| 启动日志 | `~/Library/Logs/ScreenGuard/launchd.out.log`、`launchd.err.log` | 启动任务的输出，当前无内置轮转策略 |

JSON 通常按 `0600` 保存，Application Support 中应用目录为 `0700`。偏好由系统管理，不等同于上述 JSON 权限设置。接口 IP、源地址、蓝牙设备名称、用户名、文件路径等仍属于使用/安全元数据；对外分享前脱敏。

本机界面失败摘要保留最近 24 小时、最多 500 条，去重最多 10,000 个摘要；SSH 连接摘要保留最近 30 天、最多 500 条，已确认仍连接的记录可继续保留但仍受数量上限限制。均保存于应用偏好，不保存原始认证日志。

离开记录保留最近 30 次、90 天内已结束记录，每次最多 200 条相关事件，未结束记录不按天数删除；发送成功摘要保留 24 小时、最多 2,000 条。新增渠道的 Webhook、Bot Token、Chat ID 和签名密钥均在 Keychain，不随普通偏好备份迁移。

`events.json` 解码失败时保留原文件并显示错误，新事件只暂存在内存，重启会丢失。`usage.json` 读取失败可能表现为空统计，当前没有与事件文件相同的损坏保护流程；应先备份再排查，避免继续运行写回空状态。不要把事件文件的 90 天限制套用到使用统计。

## 备份

1. 从菜单正常退出 ScreenGuard，等待最多 10 秒完成退出通知，并确认没有主进程。
2. 若由登录任务管理，正常退出不应立即拉起；不要以强制结束代替正常退出。
3. 创建私人备份，同时保存应用包、JSON 和偏好。以下示例不读取 Keychain：

```bash
backup_dir="$PWD/.build/backups/$(date +%Y%m%d-%H%M%S)"
data_dir="$HOME/Library/Application Support/ScreenGuard"
mkdir -p "$backup_dir"
chmod 700 "$backup_dir"
for name in dingtalk.json usage.json app-usage.json events.json replay.json; do
  if [[ -f "$data_dir/$name" ]]; then
    cp -p "$data_dir/$name" "$backup_dir/$name"
    chmod 600 "$backup_dir/$name"
  fi
done
# 以下通配符使用 macOS 默认 zsh 的空匹配限定符。
for path in "$data_dir"/remote-replay-*.json(N); do
  cp -p "$path" "$backup_dir/"
done
defaults export local.skyoo.ScreenGuard "$backup_dir/preferences.plist"
chmod 600 "$backup_dir/preferences.plist"
ditto ScreenGuard.app "$backup_dir/ScreenGuard.app"
```

首次运行前尚无偏好域时，`defaults export` 可能失败；其他文件备份仍应核对。偏好包含安全队列、地址和程序元数据，备份不提交到 Git。`.build/` 会被构建清理影响，需长期保留时将整个备份目录复制到另外的私人备份位置。

Keychain 不随此备份迁移到其他 Mac；迁移时在新机器重新填写密钥或使用受控的钥匙串迁移方式。不要把密钥导出到仓库、截图或工单中。

## 构建与打包

确认旧版已正常退出、完成备份和固定签名配置，再执行：

```bash
./build-app.sh
plutil -lint ScreenGuard.app/Contents/Info.plist
codesign --verify --deep --strict ScreenGuard.app
```

`build-app.sh` 会删除并重建仓库根目录的 `ScreenGuard.app`，不能在该包运行中直接覆盖。脚本不会自动备份、修改版本号、生成 ZIP、公证或发布。仅 `swift build -c release` 编译二进制时不替换安装包，适合先验证构建。

完整应用已有有效签名后，用 [package-app.sh](../package-app.sh) 生成 DMG、ZIP 和 SHA-256 校验文件：

```bash
./package-app.sh
```

默认读取仓库根目录的 `ScreenGuard.app`，输出到 `.build/packages/版本-构建号/`。也可封装已验证的发布目录副本，避免读取正在运行的应用包；应用内容相同，不需要重新编译：

```bash
./package-app.sh /完整路径/ScreenGuard.app /新的输出目录
```

脚本从 `Info.plist` 读取版本／构建号，通过 `lipo` 核对主程序和辅助进程架构，在复制前后检查签名，验证 ZIP 和压缩磁盘映像，最后生成 `SHA256SUMS.txt`。DMG 包含应用、指向 `/Applications` 的快捷方式和安装说明；ZIP 只含应用。不读取用户数据目录或偏好，不导出 Keychain，不修改正在运行的应用、不重新签名、不安装登录启动项。输出已存在时停止，不覆盖旧包；需要再次封装时指定新目录。

当前 0.12.0（build 27）的 arm64 安装包文件为：

```text
.build/packages/0.12.0-27/
  ScreenGuard-0.12.0-macOS-arm64.dmg
  ScreenGuard-0.12.0-macOS-arm64.zip
  SHA256SUMS.txt
```

核对校验文件时在上述输出目录运行 `shasum -a 256 -c SHA256SUMS.txt`。安装步骤、签名状态和已有登录启动路径的处理见 [安装文档](getting-started.md#使用已打包的应用)。这些产物被 Git 忽略，不代表已上传附件或创建公开下载。

这是本机运行包的打包流程，不表示已完成适合外部分发的公证流程。固定签名和临时签名的选择见 [安装文档](getting-started.md#从源码构建)。不要重新签名已验证的包后继续使用旧校验值。

## 启动与升级验收

同一时刻只运行一份使用此用户数据目录的应用，避免两个进程争用命令 Socket、文件和机器人连接。

0.12.0 起，在读取历史及启动机器人前取得每用户独占锁，第二个新版实例会退出并尝试激活已运行实例。首次从旧版本升级仍须正常退出旧版。若锁文件仍在但进程已结束，系统锁会自动释放，文件存在本身不表示任务仍运行，不要通过删除它来解除活跃进程的锁。

完整应用包含 `Contents/Resources/HelperIntegrity.plist`。构建时先签名辅助进程，再封存其 SHA-256、签名主包；运行前验证，禁止修改或重新签名辅助进程后继续沿用旧摘要。源码直接运行时不再自动搜索工作目录的辅助进程，远程能力需运行完整已签名应用包。

- 未使用登录任务：`open ScreenGuard.app`。
- 已安装且路径未变的登录任务：正常退出后用下方命令启动。
- 应用或仓库换了路径：先退出旧实例，再从新仓库目录执行 `./install-launch-agent.sh` 更新任务路径。

```bash
launchctl kickstart "gui/$(id -u)/local.skyoo.ScreenGuard"
```

启动后核对菜单版本、辅助功能、自动策略、统计/时间线、系统安全采样时间和钉钉状态；先发 `状态`，需要时从设置发送一次测试通知。启动消息只证明应用启动，“已连接”和测试通知分别验证私信与主动发送。

如果偏好/密钥不变，升级应保留配置；临时签名仍可能重新请求隐私或 Keychain 访问。安全基线跨重启比较，变更时间为重新观察时间，不是停机期间的精确修改时间。

### 已有部署记录

此工作区此前的本机部署按时间存入 `.build/deployments/`。如果存在 `.build/deployment-current.txt`，其中指向最近部署目录；这不是 `build-app.sh` 自动维护的标准产物。

目录可能含安装 ZIP、待安装的已签名应用、`previous-installed.app`、私人 `backup/` 和 `manifest.json`。清单记录版本、构建号、Git 提交、哈希与验证结果。不要公开整个目录，备份可能包含账号和配置；发布时只选应用 DMG／ZIP 及校验信息。

## 回滚

先正常退出当前应用，再核对目标版本及签名，保留当前包后替换。以已有部署目录的 `previous-installed.app` 为例，将路径改为实际目录：

```bash
(
  set -e
  rollback_dir="$PWD/.build/deployments/实际部署目录"
  stamp=$(date +%Y%m%d-%H%M%S)
  restore_copy="$PWD/.build/ScreenGuard.restore-$stamp.app"
  preserved_app="$PWD/.build/ScreenGuard.before-rollback-$stamp.app"
  test -d "$rollback_dir/previous-installed.app"
  test -d ScreenGuard.app
  test ! -e "$restore_copy"
  test ! -e "$preserved_app"
  ditto "$rollback_dir/previous-installed.app" "$restore_copy"
  codesign --verify --deep --strict "$restore_copy"
  mv ScreenGuard.app "$preserved_app"
  if ! mv "$restore_copy" ScreenGuard.app; then
    mv "$preserved_app" ScreenGuard.app
    exit 1
  fi
)
```

确认每条成功后，再按实际启动方式打开应用。正常情况下先只回滚应用。较老版本可能无法解码新事件类型或偏好结构；如需恢复对应数据，先额外备份当前数据，再挑选匹配版本的 `events.json`、`usage.json`、`dingtalk.json` 和偏好恢复，恢复后会丢失快照之后对应记录。

偏好通过 `defaults import local.skyoo.ScreenGuard 备份路径/preferences.plist` 恢复，应用必须关闭。恢复偏好也会恢复旧安全待发队列、布防请求和报告发送标记，可能导致重发；启动后逐项核对。

不要用旧 `replay.json` 覆盖仍有效的当前去重缓存，这会削弱对快照之后已处理消息的重放保护。缓存损坏需单独排查并保留原件，不用删除缓存作为常规修复。密钥不在文件备份内，凭据失效时在本机重新配置。

## 健康检查

检查登录任务与主进程：

```bash
launchctl print "gui/$(id -u)/local.skyoo.ScreenGuard"
pgrep -fl '/ScreenGuard.app/Contents/MacOS/ScreenGuard'
tail -n 80 "$HOME/Library/Logs/ScreenGuard/launchd.err.log"
```

未安装登录任务时，`launchctl print` 报找不到服务是正常的。日志先在本机查看，分享前脱敏。只读查询特定健康字段：

```bash
defaults read local.skyoo.ScreenGuard screenGuard.dingtalk.health.lastConnectedAt
defaults read local.skyoo.ScreenGuard screenGuard.notification.lastResult
```

字段不存在可能表示尚未产生对应记录，不代表配置被清空。不要用 `defaults read` 导出整个域到公开排障记录。

本机 Socket 只读查询示例见 [开发说明](development.md#本地命令桥)。不需要管理员账号、开放 TCP 端口或打印密钥。

## 卸载

先从菜单正常退出，再执行 `./uninstall-launch-agent.sh` 移除登录任务。确认停止后移除应用包即可停止使用；此脚本不会删除统计、审计、应用偏好或 Keychain 密钥。

需要清理数据时，先决定是否保留历史，分别处理 Application Support、应用偏好、日志、构建/部署备份及 Keychain 中该服务项目。删除或清空历史不可恢复，不作为普通排障步骤。


0.9.0 增加了 `awaySummary`，0.10.0 增加了 `sshLongConnection`，0.11.0 增加了设备事件和飞书／企业微信／Telegram 来源。回滚到不支持对应类型的旧版 时应同时恢复升级前备份的事件文件与偏好，避免旧版无法解码新增事件；不要直接覆盖运行中的数据文件。Keychain 凭据保留，不随此数据回滚删除。
