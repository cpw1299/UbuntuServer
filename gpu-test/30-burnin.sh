#!/usr/bin/env bash
# 30-burnin.sh — 阶梯压力测试 + 全程采样（温度/功耗/风扇/频率/占用）
# 用法： bash 30-burnin.sh [秒数]        默认 600（10 分钟）
#       bash 30-burnin.sh 1800          30 分钟长烤
# 产物： logs/burnin-<时间戳>.csv + 终端摘要
# 前置： 20-verify.sh 无 FAIL
set -uo pipefail

DUR=${1:-600}
IGPU_ID="0x1638"
mkdir -p logs
TS=$(date +%Y%m%d-%H%M%S)
CSV="logs/burnin-$TS.csv"

find_dgpu(){ local c b d
  for c in /sys/class/drm/card*; do
    b=${c##*/}; [[ $b =~ ^card[0-9]+$ ]] || continue
    [ -e "$c/device/device" ] || continue
    d=$(cat "$c/device/device" 2>/dev/null) || continue
    [ "$d" = "$IGPU_ID" ] && continue
    echo "$b $(readlink -f "$c/device")"; return 0
  done; return 1
}
INFO=$(find_dgpu) || { echo "[FAIL] 未检测到非核显设备，先跑 20-verify.sh"; exit 1; }
CARD=${INFO%% *}; GPU_DEV=${INFO##* }
BDF=$(basename "$GPU_DEV")
HWM=$(ls -d "$GPU_DEV"/hwmon/hwmon* 2>/dev/null | head -1)

val(){ [ -e "$1" ] && cat "$1" 2>/dev/null || echo ""; }
temp_by_label(){ local h=$1 want=$2 f lab
  for f in "$h"/temp[0-9]*_label; do
    [ -e "$f" ] || continue
    lab=$(tr 'A-Z' 'a-z' < "$f" 2>/dev/null)
    case "$lab" in *"$want"*) echo "${f%_label}_input"; return 0;; esac
  done; return 1
}
T_EDGE=$(temp_by_label "$HWM" edge || echo "$HWM/temp1_input")
T_JUNC=$(temp_by_label "$HWM" junction || echo "")
T_MEM=$(temp_by_label "$HWM" mem || echo "")
PWR=$([ -e "$HWM/power1_average" ] && echo "$HWM/power1_average" || echo "$HWM/power1_input")
clk(){ grep '\*' "$GPU_DEV/pp_dpm_sclk" 2>/dev/null | awk '{print $2}' | head -1; }

echo "=============================================================="
echo " 烤机：$BDF ($CARD)  时长 ${DUR}s  采样 5s -> $CSV"
echo " 温度源：edge=$( [ -n "$T_EDGE" ] && echo "$T_EDGE" || echo 缺失 ) junction=$( [ -n "$T_JUNC" ] && echo ok || echo 缺失 )"
echo " 请把室温写进测试记录表（冬天室温低，温度好看不代表夏天行）"
echo "=============================================================="

echo "ts,elapsed,temp_edge_C,temp_junction_C,temp_mem_C,power_W,power_cap_W,fan_rpm,core_mhz,gpu_busy_pct,vram_used_MB" > "$CSV"
START=$(date +%s)
echo "  [空载 10s 作为基线]"; sleep 10

( while :; do
    T=$(( $(date +%s) - START ))
    e=$(val "$T_EDGE"); j=$( [ -n "$T_JUNC" ] && val "$T_JUNC" || echo "" ); m=$( [ -n "$T_MEM" ] && val "$T_MEM" || echo "" )
    p=$(val "$PWR"); pc=$(val "$HWM/power1_cap"); f=$(val "$HWM/fan1_input")
    echo "$(date +%s),$T,$e,$j,$m,$p,$pc,$f,$(clk),$(val "$GPU_DEV/gpu_busy_percent"),$(val "$GPU_DEV/mem_info_vram_used")" >> "$CSV"
    sleep 5
  done ) &
SAMPLER=$!
trap '[ -n "${SAMPLER:-}" ] && kill $SAMPLER 2>/dev/null' EXIT INT TERM

echo
# 本机实测（26.04）：gpu-burn 缺 cublas_v2.h 编不出来，所以主用 stress-ng 的 gpu 负载
if command -v gpu_burn >/dev/null 2>&1 || [ -x ./gpu-burn/gpu_burn ]; then
  BIN=$(command -v gpu_burn 2>/dev/null || echo ./gpu-burn/gpu_burn)
  echo "  负载：$BIN（HIP 满载，最能压出功耗/温度/稳定性问题）"
  echo "  ⚠ 同时有核显时用 ROCR_VISIBLE_DEVICES 指定独显索引（默认 1）："
  echo "      rocminfo | grep -E 'Marketing Name|gfx'      # 看映射顺序"
  ROCR_VISIBLE_DEVICES=${ROCR_VISIBLE_DEVICES:-1} "$BIN" "$DUR"; RC=$?
elif command -v stress-ng >/dev/null; then
  echo "  负载：stress-ng --gpu 1（实测可用；注意本机构建不支持 --gpu-method）"
  stress-ng --gpu 1 --timeout "${DUR}s" --metrics-brief; RC=$?
else
  echo "[FAIL] 没有可用的 GPU 负载工具"
  echo "  装：sudo apt install -y stress-ng"
  exit 1
fi

kill $SAMPLER 2>/dev/null; SAMPLER=""

echo
echo "--- 采样摘要 ---"
awk -F, 'NR>1 && $3!="" {
  if($3+0>maxE)maxE=$3+0; if($4!="" && $4+0>maxJ)maxJ=$4+0;
  if($6!="" && $6+0>maxP)maxP=$6+0; if($8!="" && (minF==""||$8+0<minF))minF=$8+0; n++
} END {
  printf "  样本 %d\n  最高 edge %.1f C\n  最高 junction %.1f C\n  最高 PPT %.1f W\n  最低风扇 %s rpm\n",
  n, maxE/1000, maxJ/1000, maxP/1000000, (minF==""?"n/a":minF)
}' "$CSV"

echo
echo "--- 负载后内核日志（关键）---"
if sudo -n true 2>/dev/null; then
  if sudo -n dmesg | grep -Ei "amdgpu.*(ERROR|WARN|failed)|GPU reset|GPU fault|ring .* timeout|AER|thermal" | tail -20; then
    echo "  ↑ 有任何行都要保存原文（退货/保修证据）"
  else echo "  无异常日志（正常）"; fi
else
  echo "  无免密 sudo，请手动： sudo dmesg | tail -50"
fi

echo
echo "--- 判定（清单 §6 阶段 4 阈值）---"
echo "  edge 60-80C / junction 80-95C / PPT 230-250W -> 正常"
echo "  junction >105C 或出现 GPU reset / AER        -> 停测，走退货"
echo "  工具退出码 $RC（0 只代表跑完，不代表硬件合格）"
echo "=============================================================="
echo " 下一步：显存全扫（二手卡必做，12GB 全量 2 轮）"
echo "  1) 取 https://github.com/GpuZelenograd/memtest_vulkan/releases 的 linux-amd64"
echo "  2) 在 xfce/xrdp 图形会话里运行，选中 12GB 设备，跑 2 轮"
echo "  3) 要求 0 error"
