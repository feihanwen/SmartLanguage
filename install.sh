#!/usr/bin/env bash
set -euo pipefail

REPO="feihanwen/SmartLanguage"
APP_NAME="SmartLanguage.app"
DEST="/Applications/$APP_NAME"
FALLBACK_URL="https://github.com/$REPO/releases/download/v1.2.2/SmartLanguage_v1.2.2_arm64.dmg"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "❌ 仅支持 macOS / macOS only."
  exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "❌ 当前安装包仅支持 Apple Silicon (M1/M2/M3/M4) / Apple Silicon only."
  exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "$MACOS_MAJOR" -lt 14 ]]; then
  echo "❌ 需要 macOS 14.0 (Sonoma) 或更高版本 / Requires macOS 14.0+."
  exit 1
fi

TMP_DIR="$(mktemp -d)"
MOUNT_POINT="$TMP_DIR/mnt"
DMG_PATH="$TMP_DIR/SmartLanguage.dmg"

cleanup() {
  if [[ -d "$MOUNT_POINT" ]]; then
    hdiutil detach "$MOUNT_POINT" -quiet 2>/dev/null || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "🔍 正在获取最新版本 / Finding latest release..."
DMG_URL="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null \
  | grep -Eo 'https://[^"]*SmartLanguage_[^"]*_arm64\.dmg' \
  | head -n 1 || true)"

if [[ -z "$DMG_URL" ]]; then
  DMG_URL="$FALLBACK_URL"
fi

echo "⬇️  正在下载 / Downloading: $(basename "$DMG_URL")"
curl -fL --progress-bar "$DMG_URL" -o "$DMG_PATH"

echo "📦 正在安装到 /Applications..."
mkdir -p "$MOUNT_POINT"
hdiutil attach "$DMG_PATH" -nobrowse -readonly -quiet -mountpoint "$MOUNT_POINT"

if [[ ! -d "$MOUNT_POINT/$APP_NAME" ]]; then
  echo "❌ 安装包内未找到 $APP_NAME / Could not find $APP_NAME in DMG."
  exit 1
fi

pkill -x SmartLanguage 2>/dev/null || true
pkill -x LangFlow 2>/dev/null || true
rm -rf "$DEST"
ditto "$MOUNT_POINT/$APP_NAME" "$DEST"
xattr -cr "$DEST" 2>/dev/null || true

echo "✅ 安装完成！正在启动 $APP_NAME..."
open "$DEST"

echo ""
echo "💡 首次使用请在「系统设置 → 隐私与安全性 → 辅助功能」中授予权限。"
echo "   (First launch: grant Accessibility permission in System Settings.)"
