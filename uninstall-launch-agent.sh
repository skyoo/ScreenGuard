#!/bin/zsh
set -euo pipefail

agent_path="$HOME/Library/LaunchAgents/local.skyoo.ScreenGuard.plist"
launchctl bootout "gui/$(id -u)" "$agent_path" 2>/dev/null || true
rm -f "$agent_path"
echo "已卸载登录启动任务"
