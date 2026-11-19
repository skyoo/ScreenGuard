#!/bin/zsh
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$script_dir"

module_cache="${GOMODCACHE:-$(go env GOMODCACHE)}"
GOMODCACHE="$module_cache" \
GOSUMDB="${GOSUMDB:-sum.golang.org}" \
go build -trimpath -ldflags "-s -w" -o ScreenGuardDingTalk ./cmd/screenguard-dingtalk
echo "Built $script_dir/ScreenGuardDingTalk"
