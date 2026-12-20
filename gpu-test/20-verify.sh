#!/usr/bin/env bash
# 20-verify.sh — 装卡后识别校验：链路 / 显存 / 驱动 / 日志 / 温度 / ROCm
# 用法： bash 20-verify.sh
# 判据：全部 PASS 才继续烤机；任何 FAIL 先停，不要带病压测
set -uo pipefail

IGPU_ID="0x1638"          # Ryzen 5 5600G 核显 PCI device id（实测 /sys 里就是 0x1638）
PASS=0; FAIL=0
ok(){ echo "  [PASS] $*"; PASS=$((PASS+1)); }
no(){ echo "  [FAIL] $*"; FAIL=$((FAIL+1)); }
wa(){ echo "  [WARN] $*"; }

# 找"非核显"的 amdgpu 卡：必须精确匹配 cardN，跳过 cardN-DP-1 这类连接器节点
find_dgpu(){ local c b d
  for c in /sys/class/drm/card*; do
    b=${c##*/}
    [[ $b =~ ^card[0-9]+$ ]] || continue
    [ -e "$c/device/device" ] || continue
    d=$(cat "$c/device/device" 2>/dev/null) || continue
    [ "$d" = "$IGPU_ID" ] && continue
    echo "$b $(readlink -f "$c/device")"; return 0
  done
  return 1
}
# 按 label（edge/junction/mem）取温度值文件
temp_by_label(){ local h=$1 want=$2 f lab
  for f in "$h"/temp[0-9]*_label; do
    [ -e "$f" ] || continue
    lab=$(tr 'A-Z' 'a-z' < "$f" 2>/dev/null)
    case "$lab" in *"$want"*) echo "${f%_label}_input"; return 0;; esac
  done
  return 1
}
val(){ local p=$1; [ -e "$p" ] && cat "$p" 2>/dev/null || echo ""; }

mkdir -p logs
TS=$(date +%Y%m%d-%H%M%S)
LOG="logs/20-verify-$TS.txt"
exec > >(tee "$LOG") 2>&1

echo "=============================================================="
echo " 装卡后识别校验  $(date -Is)"
echo "=============================================================="

# ---------- 1. 设备识别 ----------
echo
echo "--- 1. 设备识别 ---"
INFO=$(find_dgpu) || {
  no "没找到非核显的 amdgpu 设备（cardN + device/device 存在）"
  echo "      lspci -D -nn | grep -Ei 'vga|3d|display'"
  echo "      sudo dmesg | grep -i amdgpu | tail -40"
  echo "      插槽/BIOS 排查见清单 §2.3"
  exit 1
}
CARD=${INFO%% *}; GPU_DEV=${INFO##* }
BDF=$(basename "$GPU_DEV")
echo "  卡节点：/sys/class/drm/$CARD   ->   $BDF"
echo "  vendor:device = $(val "$GPU_DEV/vendor"):$(val "$GPU_DEV/device")"
ok "检测到新增 AMD 显卡：$BDF"

DRV=$(basename "$(readlink -f "$GPU_DEV/driver" 2>/dev/null || echo none)")
[ "$DRV" = "amdgpu" ] && ok "驱动绑定 amdgpu" || no "驱动绑定为 [$DRV]，应为 amdgpu"

# ---------- 2. PCIe 链路 ----------
echo
echo "--- 2. PCIe 链路（延长线的真实体检）---"
LNK=$(sudo -n lspci -vv -s "$BDF" 2>/dev/null || true)
if [ -z "$LNK" ]; then LNK=$(lspci -vv -s "$BDF" 2>/dev/null || true); fi
if [ -z "$LNK" ] || ! echo "$LNK" | grep -q "LnkSta"; then
  echo "  当前会话读不到 LnkSta（lspci -vv 读取配置空间需要 root）。请手动执行："
  echo "    sudo lspci -vv -s $BDF | grep -E 'LnkCap:|LnkSta:'"
  echo "  期望： LnkSta: Speed 8GT/s, Width x16"
  wa "链路未能自动判定"
else
  echo "$LNK" | grep -E "LnkCap:|LnkSta:" | sed 's/^/    /'
  SPEED=$(echo "$LNK" | grep 'LnkSta:' | grep -o '[0-9.]*GT/s' | head -1)
  WIDTH=$(echo "$LNK" | grep 'LnkSta:' | grep -o 'Width x[0-9]*' | head -1 | grep -o 'x[0-9]*')
  if [ "$SPEED" = "8GT/s" ] && [ "$WIDTH" = "x16" ]; then
    ok "链路 ${SPEED} ${WIDTH}（Gen3 x16，符合 5600G 预期）"
  else
    no "链路实测 ${SPEED:-?} ${WIDTH:-?}，预期 8GT/s x16"
    echo "      处理顺序：清洁金手指 -> 重插延长线 -> 换线 -> BIOS 手动 Gen3/Gen2 复验"
  fi
fi

# ---------- 3. 显存 ----------
echo
echo "--- 3. 显存容量 ---"
VRAM=$(val "$GPU_DEV/mem_info_vram_total"); VRAM=${VRAM:-0}
VRAM_G=$(( VRAM / 1024 / 1024 / 1024 ))
echo "  mem_info_vram_total = $VRAM bytes ≈ ${VRAM_G}GiB"
if [ "$VRAM" -eq 12884901888 ]; then ok "显存 12GiB 正确"
elif [ "$VRAM" -ge 12000000000 ] && [ "$VRAM" -le 14000000000 ]; then wa "显存约 ${VRAM_G}GiB（接近 12GiB，记录具体值即可）"
else no "显存异常（${VRAM_G}GiB），可能被屏蔽或卡异常"; fi

# ---------- 4. 内核日志 ----------
echo
echo "--- 4. 内核日志（本次启动 amdgpu/AER/reset 相关）---"
ERRLINES=$(sudo -n dmesg 2>/dev/null | grep -Ei "amdgpu.*(ERROR|WARN|failed)|GPU reset|GPU fault|ring .* timeout|AER" | tail -30 || true)
if [ -z "$ERRLINES" ]; then
  if sudo -n true 2>/dev/null; then ok "无 amdgpu ERROR / GPU reset / AER 记录"
  else wa "无免密 sudo，未能自动读 dmesg；请手动： sudo dmesg | grep -Ei 'amdgpu|reset|AER' | tail -30"; fi
else
  no "发现异常日志（原文如下，保留证据）"; echo "$ERRLINES" | sed 's/^/      /'
fi
echo "  VBIOS: $(val "$GPU_DEV/bios_version")"

# ---------- 5. 传感器 ----------
echo
echo "--- 5. 传感器（空载读数）---"
HWM=$(ls -d "$GPU_DEV"/hwmon/hwmon* 2>/dev/null | head -1)
if [ -n "$HWM" ]; then
  echo "  hwmon: $HWM ($(val "$HWM/name"))"
  for f in "$HWM"/temp*_label; do [ -e "$f" ] && echo "    ${f##*/} = $(cat "$f" 2>/dev/null) -> $(val "${f%_label}_input")"; done
  echo "    power1_average = $(val "$HWM/power1_average")   power1_input = $(val "$HWM/power1_input")"
  echo "    power1_cap     = $(val "$HWM/power1_cap")"
  echo "    fan1_input     = $(val "$HWM/fan1_input")"
  ok "传感器可读（烤机脚本用同一路径采样）"
  [ -z "$(val "$HWM/power1_average")" ] && [ -z "$(val "$HWM/power1_input")" ] && wa "读不到功耗字段，只用温度/频率判断"
else
  no "读不到 GPU hwmon，驱动未完全初始化"
fi
echo
echo "  输出接口状态："
for f in /sys/class/drm/"$CARD"-*/status; do [ -e "$f" ] && echo "    $(basename "$(dirname "$f")") = $(cat "$f")"; done
echo "  全 disconnected = 没接显示器（走 xrdp 正常）；点屏验证要接显示器或 EDID 假负载"

# ---------- 6. baseline diff ----------
echo
echo "--- 6. 与装卡前基线 diff ---"
BASE=$(ls -1t logs/00-baseline-*.txt 2>/dev/null | head -1)
if [ -n "$BASE" ]; then
  TMPD=$(mktemp -d); trap 'rm -rf "$TMPD"' EXIT
  sed -n '/=== lspci -D -nn/,/=== lspci 拓扑/p' "$BASE" | grep '^[0-9a-f][0-9a-f]*:' | sort > "$TMPD/before"
  lspci -D -nn | sort > "$TMPD/after"
  echo "  新增设备："; comm -13 "$TMPD/before" "$TMPD/after" | sed 's/^/    + /'
  echo "  （无输出 = 什么都没多出来，说明设备没被识别，回查插槽/BIOS）"
else
  wa "没找到 baseline 文件（建议先跑 10-baseline.sh）"
fi

# ---------- 7. 计算栈 ----------
echo
echo "--- 7. ROCm / Vulkan / OpenCL ---"
if command -v rocm-smi >/dev/null; then
  rocm-smi --showhw 2>&1 | head -20 | sed 's/^/    /'
  if rocminfo 2>/dev/null | grep -q "gfx1101"; then ok "rocminfo 识别到 gfx1101（7700XT 目标架构）"
  else wa "rocminfo 未见 gfx1101（可能未装 rocm / 权限组未生效 / 该版本不含此架构）"; fi
else
  wa "未装 rocm（只用 Vulkan/OpenCL 也能验卡）"
fi
command -v vulkaninfo >/dev/null && { echo "  Vulkan:"; vulkaninfo --summary 2>/dev/null | grep -E "deviceName|driverName" | sed 's/^/    /'; }
command -v clinfo >/dev/null && { echo "  OpenCL:"; clinfo -l 2>/dev/null | sed 's/^/    /'; }

echo
echo "=============================================================="
echo " 结果：PASS=$PASS  FAIL=$FAIL   日志：$LOG"
if [ "$FAIL" -eq 0 ]; then echo " 可进入烤机：bash 30-burnin.sh 600"
else echo " 有 FAIL，先查问题，不要带病压测"; fi
echo "=============================================================="
