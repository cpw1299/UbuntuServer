#!/usr/bin/env bash
# 把编译好的 budgie-desktop.mo 装到 Budgie 用到的 5 个 gettext 域
# 两个 locale 目录都放：/usr/share/locale 与 /usr/share/locale-langpack
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
MO="$HERE/budgie-desktop.mo"
[ -f "$MO" ] || { echo "缺少 $MO，先跑 python3 build.py"; exit 1; }

DOMS="budgie-desktop budgie-desktop-settings budgie budgie-panel org.buddiesofbudgie.budgie-desktop-view"
D1=/usr/share/locale/zh_CN/LC_MESSAGES
D2=/usr/share/locale-langpack/zh_CN/LC_MESSAGES

sudo mkdir -p "$D1" "$D2"
for d in $DOMS; do
    sudo cp "$MO" "$D1/$d.mo"
    sudo cp "$MO" "$D2/$d.mo"
done
echo "已安装 5 个域到:"
ls -l "$D1" | grep -E 'budgie' | sed 's/^/  /'

# Budgie 控制中心借用 gnome-control-center 的中文（字符串高度重合），软链接可随语言包更新
CTRL="$D2/gnome-control-center-2.0.mo"
if [ -f "$CTRL" ]; then
    sudo rm -f "$D1/budgie-control-center-2.0.mo" "$D2/budgie-control-center-2.0.mo"
    sudo ln -s "$CTRL" "$D1/budgie-control-center-2.0.mo"
    sudo ln -s "$CTRL" "$D2/budgie-control-center-2.0.mo"
    echo "控制中心 -> 已软链接到 gnome-control-center-2.0.mo"
else
    echo "控制中心 -> 未找到 gnome-control-center-2.0.mo，跳过（可装 language-pack-gnome-zh-hans 解决）"
fi

echo
echo "抽查："
for s in "Appearance" "System Tools" "Open in Terminal"; do
    printf '  %-18s -> ' "$s"
    LANG=zh_CN.UTF-8 LANGUAGE=zh_CN gettext -d budgie-desktop "$s"
done

echo
echo "生效方式：重启桌面会话（见 restart-session.sh），或重新登录图形界面。"
