#!/usr/bin/env bash
# 40-ai-check.sh —— 算力 / AI 路径验证（本机实测替代原 40-ai-check.py）
#
# 为什么不用 PyTorch：Ubuntu 26.04 自带 Python 3.14，官方 ROCm 版 torch 轮子还没支持 3.14
# （没有 cp314 wheel，pip 装不上）。所以 AI 侧先用官方 rocBLAS 基准 hipblas-bench 验算力。
# 真要跑 PyTorch，后续用 Miniforge 建 python3.12 环境再装 rocm6.x 轮子。
#
# 前置：sudo apt install -y libhipblas3-bench
# 实测注意：在核显 gfx90c 上 rocBLAS 会因 ROCm 7 的 ROCr 断言崩溃
#   (ReleaseQueueMainScratch: Assertion `scratch.main_queue_base' failed)
# 这不代表环境坏，是 APU 上的已知问题；插上独显后按下面命令重跑，应出 Gflop/s 数字。
#
# 用法：bash 40-ai-check.sh
set -u
BENCH=${BENCH:-/usr/libexec/rocm/libhipblas3-tests/hipblas-bench}
OUT=~/gpu-test/logs
mkdir -p "$OUT"
STAMP=$(date +%Y%m%d-%H%M%S)
LOG="$OUT/40-ai-check-$STAMP.txt"

if [ ! -x "$BENCH" ]; then
  echo "[FAIL] 没找到 hipblas-bench（$BENCH），先 sudo apt install -y libhipblas3-bench"
  exit 1
fi

echo "== 当前 ROCm 可见设备 =="
rocm-smi --showhw 2>/dev/null | grep -E "0x|gfx" | head -5

run() {
  local label="$1"; shift
  echo
  echo "---- $label ----"
  echo "命令：$BENCH $*"
  timeout 180 "$BENCH" "$@" 2>&1 | grep -viE "INFO|warning|leak" | tail -6 | tee -a "$LOG"
}

# FP32：AI 训练/通用计算口径（7700XT 理论 FP32 约 35 TFLOPS）
run "FP32 sgemm 4096" -f sgemm --a_type s --b_type s --c_type s --compute_type s \
    -m 4096 -n 4096 -k 4096 -i 5
# FP16：AI 推理口径（7700XT 理论 FP16 约 70 TFLOPS）
run "FP16 gemm 4096" -f gemm_ex --a_type f16_r --b_type f16_r --c_type f16_r --d_type f16_r \
    --compute_type f32_r -m 4096 -n 4096 -k 4096 -i 5

echo
echo "结果已追加到：$LOG"
echo "判读："
echo "  · 插卡后 FP32 应 ≥ 20 TFLOPS、FP16 应 ≥ 40 TFLOPS（远高于核显 gfx90c 的个位数）"
echo "  · 出现 Assertion / abort / segfault → 记录到日志，配合 dmesg 看 dmesg | grep -i -E 'amdgpu|ring|reset'"
