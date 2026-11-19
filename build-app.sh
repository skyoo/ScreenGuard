#!/bin/zsh
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
cd "$script_dir"

signing_identity="${SCREEN_GUARD_SIGNING_IDENTITY:-}"
identity_file="$script_dir/.screen-guard-signing-identity"
if [[ -z "$signing_identity" && -s "$identity_file" ]]; then
  signing_identity="$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$identity_file")"
fi
if [[ -z "$signing_identity" ]]; then
  signing_identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F '"' '/Developer ID Application/ { print $2; exit }')"
fi

if [[ "$signing_identity" == "-" && "${SCREEN_GUARD_ALLOW_ADHOC:-0}" != "1" ]]; then
  echo "Error: ad hoc signing requires explicit SCREEN_GUARD_ALLOW_ADHOC=1." >&2
  exit 2
fi
if [[ -z "$signing_identity" ]]; then
  signing_identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F '"' '/Apple Development|Mac Developer/ { print $2; exit }')"
fi
if [[ -z "$signing_identity" ]]; then
  if [[ "${SCREEN_GUARD_ALLOW_ADHOC:-0}" == "1" ]]; then
    signing_identity="-"
    echo "Warning: SCREEN_GUARD_ALLOW_ADHOC=1; using ad hoc signing." >&2
  else
    echo "Error: no stable code-signing identity found." >&2
    echo "Set SCREEN_GUARD_SIGNING_IDENTITY to a Developer ID or Apple Development identity," >&2
    echo "or put its exact name in $identity_file." >&2
    echo "For a temporary local build only, set SCREEN_GUARD_ALLOW_ADHOC=1." >&2
    exit 2
  fi
fi

if [[ -f "$script_dir/go.mod" ]]; then
  ./build-dingtalk.sh
fi
./generate-icon.sh
swift build -c release
app_dir="$script_dir/ScreenGuard.app"
rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
cp .build/release/ScreenGuard "$app_dir/Contents/MacOS/ScreenGuard"
cp "$script_dir/Assets/ScreenGuard.icns" "$app_dir/Contents/Resources/ScreenGuard.icns"
if [[ -x "$script_dir/ScreenGuardDingTalk" ]]; then
  cp "$script_dir/ScreenGuardDingTalk" "$app_dir/Contents/Helpers/ScreenGuardDingTalk"
fi
cp Info.plist "$app_dir/Contents/Info.plist"

codesign_args=(--force --sign "$signing_identity")
if [[ "$signing_identity" != "-" ]]; then
  codesign_args+=(--options runtime --timestamp)
fi
codesign "${codesign_args[@]}" "$app_dir/Contents/Helpers/ScreenGuardDingTalk"
# Seal the final signed helper bytes; do not re-sign it after writing the digest.
helper_digest=$(shasum -a 256 "$app_dir/Contents/Helpers/ScreenGuardDingTalk" | awk '{print $1}')
/usr/libexec/PlistBuddy -c 'Clear dict' "$app_dir/Contents/Resources/HelperIntegrity.plist"
/usr/libexec/PlistBuddy -c "Add :sha256 string $helper_digest" "$app_dir/Contents/Resources/HelperIntegrity.plist"
codesign "${codesign_args[@]}" "$app_dir"
codesign --verify --deep --strict "$app_dir"
echo "Built $app_dir"
