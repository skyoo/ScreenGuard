#!/bin/zsh
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
app_path="$script_dir/ScreenGuard.app"
agent_dir="$HOME/Library/LaunchAgents"
agent_path="$agent_dir/local.skyoo.ScreenGuard.plist"
log_dir="$HOME/Library/Logs/ScreenGuard"

if [[ ! -x "$app_path/Contents/MacOS/ScreenGuard" ]]; then
  echo "请先运行 ./build-app.sh" >&2
  exit 1
fi

mkdir -p "$agent_dir"
mkdir -p "$log_dir"
cat > "$agent_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.skyoo.ScreenGuard</string>
  <key>ProgramArguments</key><array><string>$app_path/Contents/MacOS/ScreenGuard</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$log_dir/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$log_dir/launchd.err.log</string>
</dict></plist>
EOF

launchctl bootout "gui/$(id -u)" "$agent_path" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$agent_path"
echo "已安装并启动：$agent_path"
