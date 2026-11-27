# 安装与权限

[返回首页](../README.md) · [新手使用指南](user-guide.md) · [钉钉配置](dingtalk.md) · [升级与回滚](operations.md) · [常见问题](troubleshooting.md)

本文对应 ScreenGuard 0.12.1。应用是当前用户登录会话中的菜单栏程序，关闭设置窗口会继续运行；菜单中的“退出”才结束应用。登录启动也发生在用户登录后，无法覆盖 FileVault 开机解锁界面。

第一次使用可按 [新手指南](user-guide.md) 从下载开始逐步操作。安装发行包无需 Swift、Go、终端命令或钉钉凭据；后面的工具链与源码构建章节只供开发者使用。

## 使用已打包的应用

从 [GitHub Releases](https://github.com/skyoo/ScreenGuard/releases/latest) 的 **Assets** 下载 `ScreenGuard-0.12.1-macOS-arm64.dmg` 或对应 ZIP，适用于 Apple 芯片 Mac 与 macOS 13+；安装后菜单版本为 0.12.1（build 28）。本版增加 GitHub 项目主页入口，保留 0.12.0 的安全修复。当前包为 ad hoc 临时签名、未公证，固定签名与授权边界见 [源码构建](#从源码构建)。

1. 升级前从旧版菜单正常退出，保留旧包和 [数据备份](operations.md#备份)。
2. 双击 DMG，将 `ScreenGuard.app` 拖入 `Applications`（应用程序）。
3. 弹出安装磁盘，从「应用程序」启动 ScreenGuard。点击屏幕顶部的菜单栏图标，核对版本；点击齿轮打开设置。应用不会自动显示主窗口或程序坞图标。

首次打开若提示开发者无法验证，确认下载来源后，可在尝试打开后到系统设置 → 隐私与安全性 →「仍要打开」，按 [Apple 官方说明](https://support.apple.com/zh-cn/102445) 确认。若提示恶意软件或文件损坏，按 [安装排障](troubleshooting.md#下载后无法打开应用) 处理，不关闭 Gatekeeper 或 SIP。

ZIP 安装方式是解压后，将 `ScreenGuard.app` 放到固定目录并打开。现有用户可将应用替换到原安装路径，保持登录启动项的路径一致；同一时间只运行一个副本，不从挂载的 DMG 直接运行。包中包含主程序、辅助进程和图标，不包含本机账号、配置、机器人密钥或历史记录。

与安装包同目录的 `SHA256SUMS.txt` 可用于核对下载是否完整。在该目录执行：

```bash
shasum -a 256 -c SHA256SUMS.txt
```

文件应保持原名；仅下载其中一种格式时，可核对该文件对应的哈希行，未下载的另一种文件会显示缺失。校验和不是发布者身份认证。

DMG 安装不自动添加登录项。安装包用户可在 macOS 登录项中添加已安装的应用；源码仓库的 `install-launch-agent.sh` 固定指向脚本所在目录的 `ScreenGuard.app`，不会自动寻找 `~/Applications` 或 `/Applications` 中的副本。选择适合安装位置的一种方式，详见 [登录后自动启动](#登录后自动启动)。

## 首次设置

1. 点击菜单栏 ScreenGuard 图标 → 齿轮 → 常规。
2. 选择“仅熄屏”“仅锁屏”或“锁屏并熄屏”，阈值为 1～120 分钟。新配置默认启用自动控制，空闲 5 分钟后仅熄屏；升级保留已有设置。
3. 若需要锁屏，完成下方辅助功能授权，再在本机尝试一次锁屏。
4. 在统计、时间线、系统安全页查看数据。首次状态不算新登录，首次配置扫描不产生变更告警。
5. 需要钉钉私信时，按 [机器人配置](dingtalk.md#配置企业机器人) 和 [白名单 ID 获取](dingtalk.md#staff-id) 准备凭据，先只读验证；需要主动通知时，在「通知」页另外启用推送。均不配置也能使用本机功能。

菜单底部的「GitHub」及「设置 → 常规 → 关于 ScreenGuard → 项目主页」可在默认浏览器打开 [项目主页](https://github.com/skyoo/ScreenGuard)，查看源码、文档与发布版本。

“仅熄屏”调用 `pmset displaysleepnow`，不主动改变会话锁定状态；macOS 自身的锁屏策略仍可能生效。显示器休眠与整机睡眠不同，系统可因自身电源策略进入整机睡眠。

常规 → 视频与演示保护中的“启用指定应用的保持亮屏保护”默认开启。默认列表为 IINA、VLC、QuickTime Player、Safari、Chrome、Edge、Firefox、Brave、Arc，均仅保护前台应用，不包含微信等聊天应用；列入名单还必须有实际保持亮屏请求才保护。展开列表可添加／移除应用，画中画或副屏播放可单独开启该应用的“后台保护”。请求解除或不再满足前台条件后，重新等待完整空闲阈值。菜单、设置和 `状态` 显示应用名；未知最多暂缓 30 秒。未提交请求或无法关联到应用时可用“定时暂停”，详情见 [视频排障](troubleshooting.md#看视频时突然锁屏或熄屏)。

自动监控开启时，确认当前会话已锁屏且显示器仍亮后，独立等待“锁屏后熄屏”时间（默认 1 分钟，可调 1～30 分钟），再请求熄屏；视频保护和键鼠活动不延长计时。即使空闲动作选择“仅锁屏”，后续规则也仍生效。重新唤醒锁屏界面后重新等待完整时间，供用户解锁；解锁、整机睡眠、状态未知或会话切出会取消本轮计时。暂停自动监控时不执行，恢复后重新计时；普通未锁屏空闲动作仍遵循暂停恢复宽限。约每 5 秒检查一次，系统睡眠或应用未运行期间不能保证到点执行。手动／远程动作仍立即执行。

## 权限需求

| 能力 | 所需权限或配置 | 当前做法 |
| --- | --- | --- |
| 仅熄屏 | 通常不需要额外隐私授权 | 执行固定的系统显示器休眠操作 |
| 锁屏、锁屏并熄屏 | macOS 辅助功能 | 发送 Control-Command-Q，不保存密码 |
| 互动时间估算 | HID 空闲计时 | 不读取键盘字符，不安装全局输入监听 |
| 保持亮屏保护 | 只读系统电源请求及所属应用标识，无新增隐私权限 | 仅关联应用及嵌套辅助应用，不读取窗口标题或播放内容 |
| 保存/读取机器人密钥 | Keychain 项目访问 | 由主应用访问；系统可能提示允许 |
| 钉钉主动消息 | 企业机器人发送消息权限、可见范围和 Staff ID 白名单 | 与命令回复分别验证 |
| 系统安全查询 | 当前用户能读取相应系统命令和文件 | 拒绝、超时或不完整时显示未知 |

辅助功能路径：**系统设置 → 隐私与安全性 → 辅助功能 → ScreenGuard**。若列表中没有，添加当前安装路径的应用，再重新打开应用核对“权限已就绪”。参见 [Apple 授权说明](https://support.apple.com/guide/mac-help/mh43185/mac)。

当前功能不要求屏幕录制、摄像头、麦克风或完整磁盘访问，也没有用于记录按键内容的输入监控功能。本机界面失败通过当前用户可读的登录窗口日志尽力采集，不增加辅助功能权限；授权更多权限也不保证日志完整。完整系统认证事件接口需要另行开发并取得 Apple 的受限授权，当前版本未接入。

## 登录后自动启动

### 从 DMG／ZIP 安装的用户

打开 **系统设置 → 通用 → 登录项（部分系统为「登录项与扩展」）→ 登录时打开**，点「+」选择已安装的 ScreenGuard。macOS 会在这个用户登录后打开应用；这不是异常退出后的守护服务。步骤见 [Apple 登录项说明](https://support.apple.com/zh-cn/guide/mac-help/mh15189/mac)。

无需下载源码或执行下面的脚本。不要同时配置系统登录项和仓库 LaunchAgent 来启动不同副本。升级时保留安装路径；如果以前使用仓库启动项，按 [升级与回滚](operations.md) 检查旧任务，再选择一种启动方式。

### 使用源码仓库的 LaunchAgent

在仓库根目录、确认旧实例已正常退出后执行：

```bash
./install-launch-agent.sh
```

脚本写入 `~/Library/LaunchAgents/local.skyoo.ScreenGuard.plist` 并启动应用。启动项指向当前仓库中的应用路径；移动仓库后，需要从新位置重新安装启动项。

行为如下：

- 登录后运行；异常退出时由 launchd 尝试恢复，最短重启节流为 10 秒。
- 主动正常退出后不立即拉起；下次登录仍会启动，也可以手动重新打开。
- 卸载启动任务使用 `./uninstall-launch-agent.sh`。该操作也可能结束由任务管理的实例，先正常退出可保留退出通知流程。

日志位置与启动项健康检查见 [运维文档](operations.md#健康检查)。

## 环境要求

| 环节 | 要求 |
| --- | --- |
| 运行 | macOS 13 或更新版本，当前图形用户会话 |
| 从源码构建 | Command Line Tools、Swift 5.9+、Go 1.27.4+ |
| 执行项目测试 | 支持 Swift Testing 的 Swift 工具链；当前验证环境为 Swift 6.1.2 |
| 构建联网 | 首次下载 Go 模块、固定签名时间戳等环节可能需要网络 |
| 钉钉联网 | 能访问钉钉 Stream 和 OpenAPI，无需开放本机入站端口 |

检查工具链：

```bash
xcode-select -p
swift --version
go version
```

缺少 Command Line Tools 时，可运行 `xcode-select --install` 后按系统提示安装。Go 版本以 `go.mod` 为准。

## 从源码构建

以下命令均在仓库根目录执行。`build-app.sh` 会重新创建根目录的 `ScreenGuard.app`；升级前先正常退出旧实例并按 [运维说明](operations.md#备份) 备份。

查看可用身份：

```bash
security find-identity -v -p codesigning
```

使用已安装在当前用户钥匙串中的固定证书：

```bash
SCREEN_GUARD_SIGNING_IDENTITY="Developer ID Application: 你的名称 (TEAMID)" ./build-app.sh
codesign --verify --deep --strict ScreenGuard.app
open ScreenGuard.app
```

也可将准确身份名称写入仓库根目录的 `.screen-guard-signing-identity`，每次构建使用同一身份：

```bash
printf '%s\n' 'Developer ID Application: 你的名称 (TEAMID)' > .screen-guard-signing-identity
./build-app.sh
```

此文件已被 Git 忽略，不是证书文件，不包含私钥。脚本选择顺序为环境变量、身份文件、自动找到的 Developer ID、Apple Development/Mac Developer。没有可用身份时退出，不自动退回临时签名。

临时本机构建需明确选择：

```bash
SCREEN_GUARD_ALLOW_ADHOC=1 ./build-app.sh
```

这一开关允许在找不到固定身份时使用 ad hoc 签名；若已有有效固定身份仍会优先使用。固定签名有助于保持代码身份，但不保证任何系统版本都不会再次请求授权。应用标识、签名身份和安装位置应保持稳定；有关代码身份见 [Apple TN3127](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)。

构建产物是 `ScreenGuard.app`，包含 Swift 主程序、Go 钉钉辅助进程和图标。脚本不会公证应用、上传发布包或自动生成 ZIP；分发与打包见 [运维文档](operations.md#构建与打包)。

## 0.11.0 新入口与权限

- 设置 → 远程控制：钉钉及可选飞书／企业微信／Telegram 私信。推送在“通知”页独立管理，见 [接入](remote-control.md)。
- 设置 → 统计：SSH 累计与趋势，与今天／本周／本月选项联动；明细继续在系统安全。
- 设置 → 设备：网络、电池默认记录，设备通知默认关闭。蓝牙默认不采集，开启后可能请求蓝牙权限；拒绝时显示未知，不推断设备断开。可在系统设置 → 隐私与安全性 → 蓝牙中调整。无需定位、录屏或输入监控权限，详见 [设备说明](devices.md)。
