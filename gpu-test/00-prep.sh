#!/usr/bin/env bash
# 00-prep.sh — 显卡到货【之前】跑一次：装齐测试工具 + ROCm，检查权限组
# 用法： bash 00-prep.sh
# 说明：需要 sudo 密码（当前免密 sudo 未开启）
set -uo pipefail

echo "=============================================================="
echo " RX 7700 XT 前置准备（在装卡前、用核显状态下执行）"
echo " 系统：$(. /etc/os-release; echo "$PRETTY_NAME")  Kernel：$(uname -r)"
echo "=============================================================="

echo
echo "--- 1/5 基础工具（约 200MB）---"
sudo apt update || { echo "[FAIL] apt update 失败，检查源/网络"; exit 1; }
sudo apt install -y \
  pciutils lshw lm-sensors nvme-cli smartmontools \
  mesa-utils vulkan-tools vainfo ocl-icd-libopencl1 \
  clinfo nvtop stress-ng jq bc git build-essential \
  || echo "[WARN] 部分包装失败，看上面报错，缺哪个补哪个"

echo
echo "--- 2/5 权限组（ROCm 需要 render + video）---"
CUR_GROUPS=" $(id -Gn) "
for g in render video; do
  if [[ "$CUR_GROUPS" == *" $g "* ]]; then
    echo "  [$g] 已在组内"
  else
    echo "  [$g] 缺失 -> 加入"
    sudo usermod -aG "$g" "$USER"
  fi
done
echo "  ⚠ 加组后必须【注销重登或重启】才生效；本次不生效也没关系，装卡后再重启即可"

echo
echo "--- 3/5 ROCm 7.1（Ubuntu 26.04 自带 universe 包，实测下载约 3.7GB）---"
if dpkg -s rocm >/dev/null 2>&1; then
  echo "  已安装：$(dpkg-query -W -f='${Version}' rocm)"
else
  echo "  开始下载安装（网络慢就让它慢慢跑，别中断）"
  sudo apt install -y rocm || echo "[WARN] rocm 安装失败，可退化为只用 Vulkan/OpenCL 测试"
fi

echo
echo "--- 3.5/5 三个单独包（实测必须一条一条装：一个包名不存在会把整条 apt 一起拖死）---"
for p in rocm-smi rocm-opencl-icd libhipblas3-bench; do
  if dpkg -s "$p" >/dev/null 2>&1; then
    echo "  [$p] 已装"
  else
    sudo apt install -y "$p" >/dev/null 2>&1 && echo "  [$p] 装好" || echo "  [WARN] $p 装失败"
  fi
done
echo "  ⚠ 不要装 rocm-opencl / rocm-opencl-runtime（26.04 无此包名）"

echo
echo "--- 4/5 内核/设备检查 ---"
echo "  /dev/kfd : $(ls -l /dev/kfd 2>/dev/null || echo '缺失（需确认 amdgpu 已加载）')"
echo "  /dev/dri : $(ls /dev/dri 2>/dev/null | tr '\n' ' ')"
echo "  dmesg 受限：$(cat /proc/sys/kernel/dmesg_restrict)（1 表示读日志要 sudo）"

echo
echo "--- 5/6 现状快照 ---"
command -v rocminfo >/dev/null && (rocminfo 2>/dev/null | grep -E "^ *(Name|gfx|Marketing Name)" | head -12) || echo "  rocminfo 不可用"
command -v rocm-smi >/dev/null && rocm-smi --showhw 2>/dev/null | head -15 || echo "  rocm-smi 不可用"
command -v vulkaninfo >/dev/null && vulkaninfo --summary 2>/dev/null | grep -E "deviceName|driverName" | head -6
command -v clinfo >/dev/null && clinfo -l 2>/dev/null | head -6
sensors 2>/dev/null | grep -A3 amdgpu | head -8

echo
echo "--- 6/6 关键：3D 是否真的走 GPU（而不是 llvmpipe 软渲染）---"
VK=$(vulkaninfo --summary 2>/dev/null | grep -E "deviceName|driverName")
[ -n "$VK" ] && echo "$VK" | sed 's/^/  /' || echo "  vulkaninfo 不可用"
if echo "$VK" | grep -qi "llvmpipe"; then
  echo "  [FAIL] 仍是 llvmpipe 软件渲染 -> cpw 的 render/video 组未生效"
  echo "         处理： sudo usermod -aG render,video \$USER  -> 注销重登/重启 -> 复跑本脚本"
  echo "         实测证据： /dev/dri/renderD128 的 ACL 只授给了 lightdm，cpw 不在 render 组"
else
  echo "  [PASS] 已能看到硬件 Vulkan 设备（RADV）"
fi

echo
echo "=============================================================="
echo " 完成判据（装卡前应当是这种状态）："
echo "  - vulkaninfo 出现 AMD Radeon Graphics (RADV ...)，不是 llvmpipe"
echo "  - rocm-smi / rocminfo 能跑（只列出核显是正常的）"
echo "  - sensors 能读出 amdgpu 的 edge / PPT"
echo " 以上都 OK，就可以跑 10-baseline.sh 记基线，然后等卡。"
echo "=============================================================="
