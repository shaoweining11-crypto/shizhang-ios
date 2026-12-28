#!/bin/bash
# Build a device-only IPA for signing later, plus a clean copy of the Xcode sources.
set -euo pipefail
unset CDPATH
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
dist="${SHIZHANG_DIST_DIR:-$root/dist}"
derived="${DERIVED_DATA_PATH:-/private/tmp/sz-ios-release}"
ipa="$dist/拾账-未签名.ipa"
sources="$dist/拾账-iOS源码.zip"

fail() { printf '打包失败，%s\n' "$*" >&2; exit 1; }
mkdir -p "$dist"
[[ ! -d "$ipa" && ! -d "$sources" ]] || fail "输出路径已被目录占用。"
# Keep both temporary archives on the destination volume for atomic renames.
stage="$(mktemp -d "$dist/.sz-package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM

/usr/bin/xcodebuild \
    -project "$root/ios/Shizhang.xcodeproj" -scheme Shizhang \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build

product="$derived/Build/Products/Release-iphoneos/Shizhang.app"
[[ -x "$product/Shizhang" ]] || fail "未找到 Release 真机可执行文件。"
app="$stage/Payload/Shizhang.app"
mkdir -p "$stage/Payload"
/usr/bin/ditto --norsrc --noextattr --noacl "$product" "$app"
binary="$app/Shizhang"
[[ "$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$app/Info.plist")" == Shizhang ]] \
    || fail "主程序名称异常。"
[[ "$(/usr/bin/plutil -extract DTPlatformName raw -o - "$app/Info.plist")" == iphoneos ]] \
    || fail "Info.plist 未标识 iPhone 真机平台。"
[[ "$(/usr/bin/xcrun lipo -archs "$binary")" == arm64 ]] || fail "主程序必须仅包含 arm64。"
# Apple silicon simulators also run arm64. Inspect the actual Mach-O platform.
if ! /usr/bin/xcrun vtool -show-build "$binary" | /usr/bin/awk '
    $1 == "platform" { if ($2 == "IOS") device = 1; else other = 1 }
    END { exit !(device && !other) }
'; then
    fail "主程序不是 iOS 真机二进制。"
fi

# A linker can add an ad-hoc signature even when Xcode signing is disabled.
# Never edit DerivedData or silently strip an identity-signed app.
if signature="$(/usr/bin/codesign --display --verbose=4 "$binary" 2>&1)"; then
    /usr/bin/grep -Eq '^Signature=adhoc$|^CodeDirectory .*[(,]adhoc[,)]' <<<"$signature" \
        || fail "检测到非临时签名，已停止打包。"
    /usr/bin/codesign --remove-signature "$app"
fi

# Remove local/debug symbols, including absolute source paths, only from this copy.
/usr/bin/xcrun strip -S -x "$binary"
if LC_ALL=C /usr/bin/grep -a -F -q "$root/" "$binary"; then
    fail "分发文件仍包含开发目录信息。"
fi

# Check every bundled Mach-O image, including any libraries added in future builds.
find "$app" \( -name _CodeSignature -o -name CodeResources -o -name '*.mobileprovision' \
    -o -name '*.provisionprofile' \) -print > "$stage/signing-files"
[[ ! -s "$stage/signing-files" ]] || fail "分发副本中含有签名文件或描述文件。"
find "$app" -type f -print0 > "$stage/files"
while IFS= read -r -d '' item; do
    kind="$(/usr/bin/file -b "$item")"
    [[ "$kind" == *Mach-O* ]] || continue
    commands="$(/usr/bin/xcrun otool -l "$item")"
    [[ "$commands" != *LC_CODE_SIGNATURE* ]] || fail "仍存在代码签名，文件为 $item"
    if /usr/bin/codesign --display "$item" >/dev/null 2>&1; then
        fail "仍存在签名，文件为 $item"
    fi
done < "$stage/files"

/usr/bin/ditto -c -k --keepParent --norsrc --noextattr --noacl "$stage/Payload" "$stage/unsigned.ipa"
/usr/bin/unzip -tqq "$stage/unsigned.ipa"
/usr/bin/ditto -x -k "$stage/unsigned.ipa" "$stage/verify"
extracted="$stage/verify/Payload/Shizhang.app/Shizhang"
[[ -x "$extracted" ]] || fail "IPA 主程序丢失或没有执行权限。"
/usr/bin/cmp -s "$binary" "$extracted" || fail "压缩后主程序内容不一致。"

# Only archive the app's source inputs and public project metadata. In particular,
# never recurse through the Xcode workspace, local user settings, or build trees.
shopt -s nullglob
files=(
    ios/package-unsigned.sh
    ios/Shizhang.xcconfig
    ios/Shizhang-Info.plist
    ios/Shizhang.xcodeproj/project.pbxproj
    ios/Shizhang.xcodeproj/xcshareddata/xcschemes/Shizhang.xcscheme
    ios/Shizhang/*.swift
    ios/Shizhang/Assets.xcassets/Contents.json
    ios/Shizhang/Assets.xcassets/AccentColor.colorset/Contents.json
    ios/Shizhang/Assets.xcassets/AppIcon.appiconset/Contents.json
    ios/Shizhang/Assets.xcassets/AppIcon.appiconset/AppIcon.png
    ios/Shizhang/Assets.xcassets/Brand.imageset/*
    ios/Shizhang/Assets.xcassets/Crystal.imageset/Contents.json
    ios/Shizhang/Assets.xcassets/Crystal.imageset/crystal.jpg
    ios/Server/*.swift
    ios/UITests/*.swift
    ios/Tests/*.swift
    ios/Tests/*.py
    ios/Tests/*.sh
    ios/Shortcuts/*.md
)
if [[ -f ios/README.md ]]; then files+=(ios/README.md); fi
for item in "${files[@]}"; do
    [[ -f "$item" && ! -L "$item" ]] || fail "源码文件缺失或为符号链接，文件为 $item"
done
# Build the source archive with UTF-8 filenames and without macOS extended attributes.
/usr/bin/python3 -I -B - "$stage/source.zip" "$stage/entries" "${files[@]}" <<'PY'
import sys, zipfile
archive, entries, items = sys.argv[1], sys.argv[2], sys.argv[3:]
with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as pack:
    for item in items:
        pack.write(item, item)
with zipfile.ZipFile(archive) as pack:
    assert pack.testzip() is None
    names = pack.namelist()
    assert names == items
with open(entries, 'w', encoding='utf-8') as out:
    out.write('\n'.join(names) + '\n')
PY
/usr/bin/unzip -tqq "$stage/source.zip"
printf '%s\n' "${files[@]}" > "$stage/allowed"
/usr/bin/cmp -s "$stage/allowed" "$stage/entries" || fail "源码包内容与白名单不一致。"

mv -f "$stage/unsigned.ipa" "$ipa"
mv -f "$stage/source.zip" "$sources"
printf '已生成真机未签名 IPA 和 iOS 源码包\n%s\n%s\n' "$ipa" "$sources"
