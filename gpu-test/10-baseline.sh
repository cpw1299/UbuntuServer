#!/usr/bin/env bash
# 10-baseline.sh — 装卡前基线快照，装完后用于 diff 出"变化了什么"
# 用法： bash 10-baseline.sh
# 产物： logs/00-baseline-<时间戳>.txt
set -uo pipefail

TS=$(date +%Y%m%d-%H%M%S)
mkdir -p logs
OUT="logs/00-baseline-$TS.txt"

{
  echo "=== 采集时间 ==="; date -Is
  echo
  echo "=== 系统 ==="
  . /etc/os-release; echo "$PRETTY_NAME  kernel=$(uname -r)"
  echo "BIOS: $(cat /sys/class/dmi/id/bios_version 2>/dev/null) $(cat /sys/class/dmi/id/bios_date 2>/dev/null)"
  echo "BOARD: $(cat /sys/class/dmi/id/board_vendor 2>/dev/null) $(cat /sys/class/dmi/id/board_name 2>/dev/null)"
  echo "cmdline: $(cat /proc/cmdline)"
  echo
  echo "=== lspci -D -nn（完整，供 diff）==="
  lspci -D -nn
  echo
  echo "=== lspci 拓扑 ==="
  lspci -tv
  echo
  echo "=== PCIe 根端口 / 链路能力 ==="
  for b in $(lspci -D | awk '/0604/{print $1}'); do
    echo "-- $b"
    lspci -vv -s "$b" 2>/dev/null | grep -E "LnkCap:|LnkSta:" | sed 's/^/    /'
    echo "    secondary_bus=$(cat /sys/bus/pci/devices/0000:$b/secondary_bus_number 2>/dev/null)"
  done
  echo
  echo "=== DRM / GPU ==="
  ls -l /sys/class/drm/ | sed 's/^/  /'
  for c in /sys/class/drm/card*; do
    b=${c##*/}; [[ $b =~ ^card[0-9]+$ ]] || continue   # 跳过 cardN-DP-1 之类连接器节点
    [ -e "$c/device/device" ] || continue
    echo "-- $b"
    echo "   bdf      : $(basename "$(readlink -f "$c/device")")"
    echo "   vendor:dev: $(cat "$c/device/vendor" 2>/dev/null):$(cat "$c/device/device" 2>/dev/null)"
    echo "   driver   : $(basename "$(readlink -f "$c/device/driver" 2>/dev/null)")"
    echo "   vram     : $(cat "$c/device/mem_info_vram_total" 2>/dev/null)"
    for f in "$c"/card*-*/status; do [ -e "$f" ] && echo "   $(basename "$(dirname "$f")"): $(cat "$f")"; done
  done
  echo
  echo "=== hwmon ==="
  for h in /sys/class/hwmon/hwmon*; do echo "$h $(cat "$h/name" 2>/dev/null)"; done
  echo
  echo "=== sensors ==="
  sensors 2>/dev/null
  echo
  echo "=== 内存/磁盘 ==="
  free -h; echo; df -h / /home /data /boot 2>/dev/null
  echo
  echo "=== 显示/桌面会话 ==="
  pgrep -a -f "Xorg|Xvnc|xfce4-session|lightdm|xrdp" | head -8
  echo
  echo "=== Vulkan ==="
  vulkaninfo --summary 2>/dev/null | grep -E "deviceName|driverName|apiVersion" | head -10
  echo
  echo "=== OpenCL ==="
  clinfo -l 2>/dev/null | head -8
  echo
  echo "=== ROCm（若已装）==="
  command -v rocminfo >/dev/null && rocminfo 2>/dev/null | grep -E "Marketing Name|gfx" | head -10
  command -v rocm-smi >/dev/null && rocm-smi --showhw 2>/dev/null | head -12
} | tee "$OUT"

echo
echo "基线已保存：$OUT"
echo "装卡后跑 20-verify.sh，会自动和这份做 lspci 对比。"
