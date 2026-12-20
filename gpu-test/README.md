# gpu-test — RX 7700 XT 上机验收脚本包

配套文档：`../RX7700XT_外置加装与验收准备清单.md`

## 0. 现状（2026-11-16 已落地到主机 `~/gpu-test/`)

脚本已在主机上，`chmod +x` 已做，装卡前基线已生成：
`~/gpu-test/logs/00-baseline-20261116-035433.txt`（装卡后 `20-verify.sh` 会自动与它 diff）。

重新部署（改了脚本后从 Windows 本机推一遍）：

```powershell
scp -i D:\DevelopEnv\SshKeygen\192.168.1.114\192.168.1.114_key -r `
  D:\DevelopWorkspace\Cpw\Server\gpu-test cpw@192.168.1.114:~/
```

```bash
ssh cpw@192.168.1.114
cd ~/gpu-test && chmod +x *.sh && ls
```

> 脚本会写到 `./logs/`，不要在 `/tmp` 下跑（重启会丢证据）。

## 1. 执行顺序

| 时机 | 命令 | 作用 | 需要 sudo |
| :--- | :--- | :--- | :--- |
| 卡到货**前** | `bash 00-prep.sh` | 装工具 + ROCm 7.1（**本机已跑完，不必重跑**） | 是 |
| 卡到货**前** | `bash 10-baseline.sh` | 装卡前基线（**已生成**） | 部分（lspci -vv） |
| 卡到货**前** | 插槽预检（手动，见 §3） | 验证 x16 插槽能识别设备 | — |
| 插线/插卡后 | `bash 50-riser-check.sh --snapshot`（装机前先拍一次）→ 插好后 `bash 50-riser-check.sh` | 查延长线通路、链路速率宽度、AER 误码 | — |
| 装卡后首次开机 | `bash 20-verify.sh` | 链路/显存/驱动/日志/传感器全检 | 部分 |
| 20-verify 无 FAIL | `bash 30-burnin.sh 600` → `1800` | 阶梯压力 + 5s 采样 CSV | 是（读 dmesg） |
| 烤机后 | `memtest_vulkan`（手动） | 12GB 显存全扫 2 轮 | — |
| 功能验证 | `bash 40-media-check.sh` | VAAPI 硬解硬编 / Vulkan / OpenCL | — |
| 功能验证 | `bash 40-ai-check.sh` | hipblas-bench 算力（FP32/FP16） | — |
| 全程 | 填 `测试记录表.md` | 验收凭据 | — |

## 2. 工具现状（本机实测结论，别重复踩坑）

| 工具 | 状态 |
| :--- | :--- |
| `stress-ng --gpu 1` | ✅ 已装、实测可用（核显 15s → 8889 bogo ops，passed）。**烤机主力** |
| `rocm-smi` / `rocminfo` / `hipcc` | ✅ 已装（ROCm 7.1，装在 `/usr`，**没有 `/opt/rocm`**） |
| `clinfo` | ✅ 有平台：`AMD Accelerated Parallel Processing / gfx90c`（包名 `rocm-opencl-icd`） |
| `hipblas-bench` | ✅ 已装 `libhipblas3-bench`，路径 `/usr/libexec/rocm/libhipblas3-tests/hipblas-bench`；**核显上会崩（ROCr 断言），插卡后重跑** |
| `gpu-burn` | ❌ **编不出来**：26.04 的 hipBLAS 没有 `cublas_v2.h` 兼容头，`make` 必报 `'cublas_v2.h' file not found`。放弃 |
| `memtest_vulkan` | ✅ **v0.5.0 已部署**到 `~/gpu-test/tools/memtest_vulkan`（sha256 校验一致，实测能列出核显 + llvmpipe 两个设备）。用法见 §2.1 |
| `compute-bench` | ✅ 已编好（`gfx90c`+`gfx1101` 双架构），既能测 FP32 算力，也能做 **12GB 显存全盘校验**（`./compute-bench memtest 12`） |
| PyTorch | ❌ 不装：Python 3.14.4 没有官方 ROCm 轮子（无 cp314） |

### 2.1 显存全盘校验（memtest_vulkan 已就位）

**v0.5.0 已部署**：`~/gpu-test/tools/memtest_vulkan`（827KB，sha256 `0e058c28…1d52` 与 GitHub 公布值一致；原始包留了一份在 `gpu-test/tools/*.tar.xz`）。

用法（不需要图形会话，有 Vulkan 就能跑）：

```bash
cd ~/gpu-test/tools && ./memtest_vulkan
# 启动即列出设备：
#   1: Bus=0x06:00 DevId=0x1638   11GB AMD Radeon Graphics (RADV RENOIR)   ← 现在的核显
#   2: Bus=0x00:00 DevId=0x0000   31GB llvmpipe (LLVM 21.1.8)              ← 软渲染，别选
# 装卡后会多出 12GB 的 NAVI33(7700XT) 设备 -> 选它
# 选完自动开跑 5 分钟标准测试；Ctrl+C 结束；判据：0 error
# 二手卡跑 2 轮（约 10–20 分钟）
```

**怎么下下来的（下次同类下载可复用）**：直链在 Windows `Invoke-WebRequest` 和主机 `curl` 上都被 TLS 拦（`unexpected eof while reading`）。可行路径是**浏览器走代理**：先打开资产列表页 `https://github.com/GpuZelenograd/memtest_vulkan/releases/expanded_assets/v0.5.0`（releases 主页面里的 "Assets" 是异步加载的，直接抓主页拿不到链接），再对该资产链接触发下载。

备份方案（完全不依赖网络）：`./compute-bench memtest 12` —— HIP 全盘写入 + 校验 2 轮，报"合计错误 0 个"即通过。**两条路径各跑一遍最稳**（Vulkan 路径 + HIP 路径）。

⚠ **实测已知问题**：HIP kernel 在核显 `gfx90c` 上一启动就撞 ROCr 断言（`ReleaseQueueMainScratch`），所以 `compute-bench` 现在在核显上跑不出结果，等独显到货在 `gfx1101` 上跑；而 Vulkan / OpenCL / GL 路径在核显上是正常的（`memtest_vulkan`、`stress-ng --gpu` 均已实测通过）。

## 3. 手动步骤（脚本管不了的）

1. **插槽预检**：任意 PCIe 卡（+延长线）插 x16，开机看 `lspci -D -nn` 是否新增。
   - 不新增 → BIOS `Load UEFI Defaults` → 开 `Above 4G Decoding` / `Re-Size Bar` → 再试 → 仍不行清 CMOS。
2. **BIOS 五项**（清单 §2.4）：Above 4G=Enabled、Re-Size BAR=Enabled、Primary Graphics=IGD、PCIe1 Speed=Auto、CSM=Disabled。
3. **双电源联动裸测**：Add2PSU 接好，只挂风扇，验证主电源开→副电源同步启、主电源关→副电源同步停。
4. **点屏验证**：显示器接卡的 HDMI/DP，看 `/sys/class/drm/cardX-HDMI-A-1/status` 变 `connected` 且出画面。
5. **冷启动 ×5 / 断电恢复 ×2**（检验延长线接触与同步线可靠性）。

## 4. 判读要点

- `LnkSta: Speed 8GT/s, Width x16` 是唯一合格链路；出现 `x8`/`5GT/s` 先怀疑线。
- `mem_info_vram_total` 必须是 `12884901888`（12GiB）。
- 任何 `GPU reset` / `ring ... timeout` / `AER` 都算硬件不合格，先退货再研究。
- `junction`（hotspot）>105℃ 且风扇满转，属于散热不合格（先降压，仍超标就退）。
- 核显是 `gfx90c`，`gfx1101` 才是 7700XT；涉及设备索引的命令（`ROCR_VISIBLE_DEVICES`）要挑对。
- PPT 口径：白金版官方 **230W TBP**（AMD 公版 245W），测到 230±15W 属正常。
