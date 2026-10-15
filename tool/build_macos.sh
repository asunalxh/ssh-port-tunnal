#!/usr/bin/env bash
#
# 在 macOS 上构建 SSH Tunnal：编译 -> 签名 -> 打包 zip 与 dmg。
#
# dmg 采用标准的「拖入 Applications」布局：左侧是 app，右侧是 Applications
# 软链接，并附带一份首次打开说明（ad-hoc 签名会被 Gatekeeper 拦截）。
#
# 用法：
#   bash tool/build_macos.sh [版本号]     # 版本号缺省时取 pubspec.yaml
#
# 可选环境变量：
#   DEVELOPER_ID   正式签名证书名，例如
#                  "Developer ID Application: Your Name (TEAMID)"。
#                  不设置则做 ad-hoc 签名（本机可运行，对外分发会被拦截）。
#   NOTARY_PROFILE notarytool 的 keychain profile 名。设置后对 app 公证并装订。

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="SSH Tunnal"

VERSION="${1:-$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' pubspec.yaml | head -n1)}"
ARCH="$(uname -m)"                    # Apple Silicon 上为 arm64
APP="build/macos/Build/Products/Release/${APP_NAME}.app"
OUT="dist"
ZIP="$OUT/ssh-tunnal-macos-${ARCH}-v${VERSION}.zip"
DMG="$OUT/ssh-tunnal-macos-${ARCH}-v${VERSION}.dmg"

if [[ ! -d "macos" ]]; then
  echo "请在项目根目录执行本脚本（未找到 macos/）" >&2
  exit 1
fi

echo "==> 构建 macOS release（v${VERSION}, ${ARCH}）"
flutter build macos --release --dart-define=APP_VERSION="$VERSION"

if [[ ! -d "$APP" ]]; then
  echo "未找到产物：$APP" >&2
  exit 1
fi

echo "==> 签名"
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "    使用 Developer ID：$DEVELOPER_ID"
  codesign --force --deep --options runtime --timestamp \
    --sign "$DEVELOPER_ID" "$APP"
else
  echo "    未设置 DEVELOPER_ID，使用 ad-hoc 签名（仅本机可用）"
  codesign --force --deep --sign - "$APP"
fi
codesign --verify --verbose=2 "$APP"

rm -rf "$OUT"
mkdir -p "$OUT"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> 公证 app（profile: $NOTARY_PROFILE）"
  xcrun notarytool submit "$APP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
fi

echo "==> 打包 zip"
# 用 ditto 才能保留 bundle 内的符号链接与可执行权限。
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> 制作 dmg（含 Applications 快捷方式与安装说明）"
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/安装说明.txt" <<'TXT'
SSH Tunnal 安装说明
===================

安装
----
把左边的「SSH Tunnal」拖到右边的「Applications」文件夹，即可完成安装。

首次打开（重要）
----------------
当前版本使用 ad-hoc 签名，没有 Apple 公证，直接双击会被 Gatekeeper 拦截。
请用下面任一方式打开：

1) 在「应用程序」里右键点击 SSH Tunnal，选择「打开」，再点弹窗里的「打开」。
   之后就能正常双击启动了。

2) 如果提示「已损坏」或「无法验证开发者」，打开「终端」执行：

     xattr -dr com.apple.quarantine "/Applications/SSH Tunnal.app"

   然后重新打开。

权限
----
应用需要建立 SSH 出站连接并监听本机端口（用于端口转发）。
首次运行如系统询问网络权限，请允许。

卸载
----
把「应用程序」里的 SSH Tunnal 拖到废纸篓即可；本地配置在
~/Library/Application Support/com.asunalxh.sshTunnal/ 下，可一并删除。
TXT

# 用 srcfolder 打包整个 staging 目录，得到标准的拖拽安装镜像。
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "==> 公证 dmg"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

echo
echo "完成，产物在 $OUT/ ："
ls -lh "$OUT"
