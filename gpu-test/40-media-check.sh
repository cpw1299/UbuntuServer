#!/usr/bin/env bash
# 40-media-check.sh — 视频硬解/硬编 + Vulkan + OpenCL 功能验证
# 用法： bash 40-media-check.sh
set -uo pipefail

IGPU_ID="0x1638"
mkdir -p logs; TS=$(date +%Y%m%d-%H%M%S); LOG="logs/40-media-$TS.txt"
exec > >(tee "$LOG") 2>&1

# 定位独显的 render 节点（iGPU 一般是 renderD128，新卡是另一个）
RENDER=""
for r in /sys/class/drm/renderD*; do
  [[ ${r##*/} =~ ^renderD[0-9]+$ ]] || continue
  [ -e "$r/device/device" ] || continue
  [ "$(cat "$r/device/device")" = "$IGPU_ID" ] && continue
  RENDER="/dev/$(basename "$r")"; break
done

echo "=============================================================="
echo " 媒体/图形功能验证  $(date -Is)"
echo " 独立显卡 render 节点：${RENDER:-未检测到}"
echo "=============================================================="

if [ -z "$RENDER" ]; then
  echo "[FAIL] 找不到独显 render 节点，先跑 20-verify.sh"
  exit 1
fi

echo
echo "--- 1. VAAPI 能力 ---"
if command -v vainfo >/dev/null; then
  vainfo --display drm --device "$RENDER" 2>&1 | sed -n '1,40p' | sed 's/^/  /'
  echo "  期望：出现 H.264 / HEVC / AV1 的 VAProfileXXX_VAAPI 条目"
else
  echo "  未装 vainfo：sudo apt install -y vainfo（不要装 libva-utils，26.04 没这个包）"
fi

echo
echo "--- 2. 硬解（4K H.264，30fps，30s 测试源）---"
time ffmpeg -hide_banner -loglevel warning \
  -vaapi_device "$RENDER" \
  -f lavfi -i testsrc2=size=3840x2160:rate=30:duration=30 \
  -vf 'format=nv12,hwupload' -c:v h264_vaapi -b:v 20M -y /tmp/hw_test_h264.mp4 2>&1 | tail -5
ls -lh /tmp/hw_test_h264.mp4 2>/dev/null || echo "  [FAIL] 硬编未产出文件（查 vainfo 是否缺 HEVC/H264 profile）"

echo
echo "--- 3. 硬编 HEVC（若上一步 h264 正常，这步验证 HEVC 编码器）---"
time ffmpeg -hide_banner -loglevel warning \
  -vaapi_device "$RENDER" \
  -f lavfi -i testsrc2=size=3840x2160:rate=30:duration=30 \
  -vf 'format=nv12,hwupload' -c:v hevc_vaapi -b:v 20M -y /tmp/hw_test_hevc.mp4 2>&1 | tail -5
ls -lh /tmp/hw_test_hevc.mp4 2>/dev/null

echo
echo "--- 4. 解码回放（软解 vs 硬解耗时对比）---"
if [ -f /tmp/hw_test_h264.mp4 ]; then
  echo "  硬解："; time ffmpeg -hide_banner -loglevel error -hwaccel vaapi -hwaccel_device "$RENDER" \
    -i /tmp/hw_test_h264.mp4 -f null - 2>&1 | tail -3
  echo "  软解："; time ffmpeg -hide_banner -loglevel error -i /tmp/hw_test_h264.mp4 -f null - 2>&1 | tail -3
  echo "  期望：硬解明显更快（<0.5x 实时），且无 'Failed to initialise VAAPI'"
fi

echo
echo "--- 5. Vulkan 设备 ---"
command -v vulkaninfo >/dev/null && vulkaninfo --summary 2>/dev/null \
  | grep -E "GPU[0-9]|deviceName|driverName|driverInfo|apiVersion" | head -20 | sed 's/^/  /'
echo "  期望：多出一个 'AMD Radeon RX 7700 XT (RADV NAVI32)' 或类似设备"

echo
echo "--- 6. OpenCL 设备 ---"
command -v clinfo >/dev/null && clinfo -l 2>&1 | head -10 | sed 's/^/  /' || echo "  未装 clinfo"

echo
echo "--- 7. 3D 稳定性（有图形会话时）---"
if [ -n "${DISPLAY:-}" ] && command -v glmark2 >/dev/null; then
  echo "  在 xfce/远程桌面会话里跑： glmark2 --fullscreen  （记录分数）"
else
  echo "  当前无 DISPLAY，跳过。请在 xfce 桌面/xrdp 会话内执行： glmark2 -s 1920x1080"
  echo "  （7700XT 在 glmark2 上的参考量级：得分 > 10000 且无花屏）"
fi

echo
echo "日志：$LOG"
