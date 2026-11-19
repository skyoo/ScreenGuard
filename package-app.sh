#!/bin/zsh
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
if (( $# > 2 )); then
  print -u2 -- "Usage: $0 [ScreenGuard.app] [output-directory]"
  exit 2
fi
app_dir="${1:-$script_dir/ScreenGuard.app}"
app_dir="${app_dir:A}"
plist_file="$app_dir/Contents/Info.plist"
main_binary="$app_dir/Contents/MacOS/ScreenGuard"
helper_binary="$app_dir/Contents/Helpers/ScreenGuardDingTalk"
if [[ ! -f "$plist_file" || ! -x "$main_binary" || ! -x "$helper_binary" ]]; then
  print -u2 -- "Error: a complete, already built ScreenGuard.app is required."
  exit 2
fi
plutil -lint "$plist_file"
codesign --verify --deep --strict "$app_dir"
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist_file")
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist_file")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist_file")
if [[ "$bundle_id" != "local.skyoo.ScreenGuard" || ! "$version" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$' || ! "$build" =~ '^[0-9][0-9.]{0,31}$' ]]; then
  print -u2 -- "Error: invalid application identity or version."
  exit 2
fi
main_archs=$(lipo -archs "$main_binary")
helper_archs=$(lipo -archs "$helper_binary")
case "$main_archs" in
  arm64) package_arch=arm64 ;;
  x86_64) package_arch=x86_64 ;;
  "arm64 x86_64"|"x86_64 arm64") package_arch=universal ;;
  *) print -u2 -- "Error: unsupported architecture: $main_archs"; exit 2 ;;
esac
for binary_arch in ${=main_archs}; do
  if [[ " $helper_archs " != *" $binary_arch "* ]]; then
    print -u2 -- "Error: the helper does not support $binary_arch."
    exit 2
  fi
done
artifact_dir="${2:-$script_dir/.build/packages/$version-$build}"
mkdir -p "$artifact_dir"
artifact_dir="${artifact_dir:A}"
artifact_base="ScreenGuard-$version-macOS-$package_arch"
for artifact_name in "$artifact_base.dmg" "$artifact_base.zip" SHA256SUMS.txt; do
  if [[ -e "$artifact_dir/$artifact_name" ]]; then
    print -u2 -- "Error: output already exists: $artifact_dir/$artifact_name (choose a new output directory)."
    exit 2
  fi
done
work_dir=$(mktemp -d "$artifact_dir/.package.XXXXXX")
trap 'rm -rf -- "$work_dir"' EXIT
mkdir "$work_dir/image"
ditto "$app_dir" "$work_dir/image/ScreenGuard.app"
codesign --verify --deep --strict "$work_dir/image/ScreenGuard.app"
cmp "$main_binary" "$work_dir/image/ScreenGuard.app/Contents/MacOS/ScreenGuard"
cmp "$helper_binary" "$work_dir/image/ScreenGuard.app/Contents/Helpers/ScreenGuardDingTalk"
ln -s /Applications "$work_dir/image/Applications"
cat > "$work_dir/image/安装说明.txt" <<EOF
ScreenGuard $version（build $build）
适用于 macOS 13 或更新版本；架构：$package_arch。

1. 升级前从菜单正常退出旧版，并备份原数据。
2. 将 ScreenGuard.app 拖到 Applications（应用程序），然后弹出安装磁盘。
3. 从应用程序目录启动；需要锁屏时，在系统设置中授予当前副本辅助功能权限。

现有用户也可以将应用替换到原安装路径，以保持登录启动项路径一致。
仓库安装的登录启动项固定指向仓库内应用，拖入 Applications 不会自动更新它。
不要同时运行两个副本，也不要直接从安装磁盘运行。

此包只包含应用和安装说明，不包含用户配置、机器人密钥或使用记录。
打包脚本不重新签名或公证；请按来源及签名状态选择可信安装包。
EOF
ditto -c -k --sequesterRsrc --keepParent "$work_dir/image/ScreenGuard.app" "$work_dir/$artifact_base.zip"
unzip -tq "$work_dir/$artifact_base.zip"
hdiutil create -quiet -volname "ScreenGuard $version" -srcfolder "$work_dir/image" -fs HFS+ -format UDZO "$work_dir/$artifact_base.dmg"
hdiutil verify "$work_dir/$artifact_base.dmg"
mv "$work_dir/$artifact_base.zip" "$artifact_dir/$artifact_base.zip"
mv "$work_dir/$artifact_base.dmg" "$artifact_dir/$artifact_base.dmg"
cd "$artifact_dir"
shasum -a 256 "$artifact_base.dmg" "$artifact_base.zip" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
print -r -- "DMG: $artifact_dir/$artifact_base.dmg"
print -r -- "ZIP: $artifact_dir/$artifact_base.zip"
print -r -- "SHA256: $artifact_dir/SHA256SUMS.txt"
