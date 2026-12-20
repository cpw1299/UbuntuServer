#!/usr/bin/env bash
# 重建 Budgie 会话（apply 新翻译 / 修面板异常时用）
#
# 为什么是这个顺序：budgie-session 会留下孤儿进程抢 D-Bus 名字，必须
# 停服务 -> 清孤儿 -> 删 wayland socket -> 起服务，否则新会话 1 秒内退出。
# 另外不能 `pkill -f 'budgie-'`，会匹配到脚本自身把 SSH 打死。
set -u
export XDG_RUNTIME_DIR=/run/user/1000

echo "[1/5] 停 wayvnc 与桌面会话"
systemctl --user stop budgie-wayvnc.service >/dev/null 2>&1 || true
sudo systemctl stop budgie-physical >/dev/null 2>&1 || true
sleep 2

echo "[2/5] 清孤儿进程"
for p in labwc budgie-panel budgie-daemon swaybg wayvnc budgie-session; do
    pkill -x "$p" 2>/dev/null || true
done
pkill -f 'budgie-session-binary' 2>/dev/null || true
pkill -f '/usr/libexec/budgie-desktop' 2>/dev/null || true
pkill -f 'org.buddiesofbudgie' 2>/dev/null || true
sleep 2
rm -f /run/user/1000/wayland-* /run/user/1000/wayland-0.lock

echo "[3/5] 启动会话"
sudo systemctl start budgie-physical
sleep 15

echo "[4/5] 启动 wayvnc + 固定 user manager 语言"
systemctl --user set-environment LANG=zh_CN.UTF-8 LANGUAGE=zh_CN >/dev/null 2>&1 || true
systemctl --user start budgie-wayvnc.service >/dev/null 2>&1 || true
sleep 5

echo "[5/5] 核验"
for n in labwc budgie-panel budgie-daemon wayvnc; do
    PID=$(pgrep -x "$n" | head -1)
    printf '  %-14s pid=%-7s ' "$n" "${PID:-none}"
    [ -n "${PID:-}" ] && tr '\0' '\n' < "/proc/$PID/environ" 2>/dev/null \
        | grep -E '^(LANG|LANGUAGE)=' | tr '\n' ' '
    echo
done
ss -ltn | grep 5900 | sed 's/^/  5900: /' || echo "  5900: 未监听"
