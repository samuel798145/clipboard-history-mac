#!/bin/bash
set -e
cd "$(dirname "$0")"

./build.sh

# Kill any existing instance, then launch the new one
pkill -x ClipboardHistory 2>/dev/null || true
sleep 0.2
open "build/ClipboardHistory.app"

echo "已启动，菜单栏顶部右侧会出现一个剪贴板图标。"
echo "按 ⌘⇧V 弹出历史，↑↓ 选择，↩ 确认；之后 ⌘V 粘贴。"
