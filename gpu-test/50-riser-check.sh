#!/usr/bin/env bash
# 50-riser-check.sh — PCIe 延长线 + 插在延长线上的设备（显卡或探针卡）检测
#
# 核心事实：被动延长线（只有线+金手指，没有芯片）【没有任何 ID】，永远不可能被 lspci 看到。
# 能检测到的只有三样：
#   1) 延长线末端有没有设备被枚举（= 链路训练成功，线通）
#   2) 链路协商出的速率/宽度（= 线的信号质量够不够跑 x16 Gen3）
#   3) AER 错误计数 / 内核链路日志（= 线是否偶发误码）
#
# 用法：
#   bash 50-riser-check.sh                 # 插好线+设备后，检测并和上次快照对比
#   bash 50-riser-check.sh --snapshot      # 只拍当前快照（装机前先拍一次）
#
# 期望读法：
#   只插线、没插卡        -> 没有新增设备，这是正常的（线本身不可见）
#   插了 x1 探针卡        -> 新增设备，但 Width 只会是 x1（x1 卡只能训到 x1，验不了 16 lane）
#   插了显卡(x16)         -> 新增 VGA 设备，LnkSta = 8GT/s x16 才算合格
set -uo pipefail

IGPU_ID="0x1638"
mkdir -p logs
TS=$(date +%Y%m%d-%H%M%S)
SNAP="logs/50-lspci-$TS.txt"

snapshot(){
  {
    echo "# taken $(date -Is)  kernel=$(uname -r)"
    lspci -D -nn
  } > "$SNAP"
  echo "快照已保存：$SNAP"
}

if [ "${1:-}" = "--snapshot" ]; then snapshot; exit 0; fi

echo "=============================================================="
echo " PCIe 延长线 / 上游插槽 / 下游设备 检测   $(date -Is)"
echo "=============================================================="

# ---------- 0. 拍快照并和上一次比较 ----------
PREV=$(ls -1t logs/50-lspci-*.txt 2>/dev/null | grep -v "$SNAP" | head -1 || true)
snapshot

echo
echo "--- 1. 和上一次快照对比（看有没有“新东西”冒出来）---"
if [ -n "$PREV" ]; then
  echo "  对比基准：$PREV"
  TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
  grep -E '^[0-9a-f]{4}:' "$PREV" | grep -v '^#' | sort > "$TMPD/b"
  grep -E '^[0-9a-f]{4}:' "$SNAP" | grep -v '^#' | sort > "$TMPD/a"
  NEW=$(comm -13 "$TMPD/b" "$TMPD/a")
  GONE=$(comm -23 "$TMPD/b" "$TMPD/a")
  if [ -n "$NEW" ]; then echo "  新增："; echo "$NEW" | sed 's/^/    + /'
  else echo "  新增：无（如果这时延长线末端插着设备，说明没枚举成功 -> 看第 4、5 节）"; fi
  [ -n "$GONE" ] && { echo "  消失："; echo "$GONE" | sed 's/^/    - /'; }
else
  echo "  没有历史快照，只能看当前状态（下次先跑 --snapshot）"
fi

# ---------- 2. 上游插槽（CPU 侧 PEG 根端口）----------
echo
echo "--- 2. 上游插槽状态（CPU 直连的 x16 槽）---"
if [ -d /sys/bus/pci/devices/0000:00:01.1 ]; then
  SB=$(cat /sys/bus/pci/devices/0000:00:01.1/secondary_bus_number 2>/dev/null)
  echo "  00:01.1 存在，secondary bus = ${SB:-?}"
  echo "  （有设备时，卡会出现在 0000:${SB:-xx}:00.0）"
else
  echo "  00:01.1 ABSENT —— 这正是 11-16 就记录到的疑点"
  echo "  判读：若此刻延长线末端【确实插着卡】却仍 ABSENT，说明链路没起来（插槽/线/BIOS 三选一）"
  echo "        若此刻末端【空着】，ABSENT 属于正常范围，等插卡再看"
fi
echo "  提示：当前所有总线"
for b in /sys/class/pci_bus/*; do printf "    bus %s -> %s\n" "${b##*/}" "$(ls "$b/devices" 2>/dev/null | tr '\n' ' ')"; done

# ---------- 3. 下游设备（显卡 / 探针卡）逐个体检 ----------
echo
echo "--- 3. 下游设备逐个体检 ---"
FOUND=0
for c in /sys/class/drm/card*; do
  b=${c##*/}; [[ $b =~ ^card[0-9]+$ ]] || continue
  [ -e "$c/device/device" ] || continue
  [ "$(cat "$c/device/device")" = "$IGPU_ID" ] && continue   # 跳过核显
  FOUND=1
  DEV=$(readlink -f "$c/device"); BDF=$(basename "$DEV")
  echo "  == $BDF ($b) =="
  echo "     vendor:device : $(cat "$DEV/vendor"):$(cat "$DEV/device")"
  echo "     driver        : $(basename "$(readlink -f "$DEV/driver" 2>/dev/null)")"
  # 链路（优先 sysfs，普通用户可读）
  for f in max_link_speed max_link_width current_link_speed current_link_width; do
    [ -e "/sys/bus/pci/devices/$BDF/$f" ] && echo "     $f : $(cat "/sys/bus/pci/devices/$BDF/$f")"
  done
  # AER 计数（这条最能量化"延长线好不好"）
  for f in aer_dev_correctable aer_dev_nonfatal aer_dev_fatal; do
    if [ -e "/sys/bus/pci/devices/$BDF/$f" ]; then
      echo "     $f : $(tr '\n' ' ' < "/sys/bus/pci/devices/$BDF/$f")"
    fi
  done
  # 显存（只对显卡有意义）
  [ -e "$DEV/mem_info_vram_total" ] && echo "     vram_total    : $(cat "$DEV/mem_info_vram_total") bytes"
  # 保障：BAR 是否分配成功
  [ -e "/sys/bus/pci/devices/$BDF/resource" ] && echo "     BAR 前几行    :" && head -6 "/sys/bus/pci/devices/$BDF/resource" | sed 's/^/       /'
done

# 非 DRM 的普通 PCI 设备（比如插的是网卡探针）
OTHERS=$(lspci -D -nn | grep -Ev "1022:|^0000:06:|^0000:05:|^0000:03:|^0000:04:|^0000:01:|^0000:02:" || true)
if [ -n "$OTHERS" ]; then
  echo
  echo "  另外还有这些（可能是你的探针卡/延长线上的开关芯片）："
  echo "$OTHERS" | sed 's/^/    /'
fi
[ "$FOUND" -eq 0 ] && echo "  （没有非核显的 DRM 设备：要么没插卡、要么卡没枚举成功）"

# ---------- 4. 链路训练 / BAR / AER 的内核证据 ----------
echo
echo "--- 4. 内核日志证据（adm 组可读 journal，不必 sudo）---"
journalctl -k -b --no-pager 2>/dev/null \
  | grep -Ei "pcie|link up|link down|BAR .*failed|amdgpu|AER" | tail -30 | sed 's/^/  /' \
  || echo "  journalctl 读不到（可用 sudo dmesg 代替）"

# ---------- 5. 结论 ----------
echo
echo "=============================================================="
echo " 判读标准（把这三条一起看，别单看一条）"
echo "  1) 有新增设备        -> 插槽+延长线通路 OK"
echo "  2) current_link_speed/width 达到 8.0 GT/s PCIe / x16 -> 线能跑满 Gen3 x16"
echo "     只出现 x1/x4 或 5.0 GT/s -> 线上信号不够，先清洁金手指/重插/换线"
echo "  3) aer_dev_correctable 冒数字 -> 线在偶发误码（长期会随机死机，直接换线）"
echo
echo " 常见误判：只插了延长线、末端空着，就断言“插槽坏了”——错，线本身没有任何 ID，"
echo " 必须靠末端设备才能触发链路训练。"
echo "=============================================================="
