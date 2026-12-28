# 个人主机软硬件配置说明书

> 主机：`ubuntupc`（别名 `114` / `ubuntu` / `40`，`cpw@192.168.1.114`）
> 更新日期：2026-12-28（采集方式：`tmcp.ps1 run` 只读探查）
> 本文件取代此前的 `ServerInfo.md`、`ServerInfo_2.md`、`ServerInfo_3.md`（2026-10-16）。

## 一、 硬件配置概览

| 硬件组件 | 规格型号 |
| :--- | :--- |
| **主板** | 华擎 ASRock B550M-ITX/ac（BIOS/固件 P3.90，2025-10-01） |
| **处理器 (CPU)** | AMD Ryzen 5 5600G（6 核 12 线程，带 Radeon Vega 核显） |
| **内存 (RAM)** | 32GB DDR4（系统可见 30GiB / 30943 MiB） |
| **硬盘 (SSD)** | WD Blue SN570 1TB NVMe SSD，固件 `234110WD`（`/dev/nvme0n1`，931.5GiB） |
| **显卡** | 仅核显 AMD Cezanne Radeon Vega（`amdgpu` 驱动）；**未检测到独立显卡**（`lspci` 中无 RX 7700 XT 等独显） |
| **有线网卡** | Realtek RTL8111/8168/8211/8411 PCIe 千兆网卡（`enp3s0`，`10ec:8168`）※ 与主板手册标注的 Intel I219-V 不一致，以实测为准 |
| **无线 / 蓝牙** | Intel Wireless-AC 3168（`wlp4s0`，当前 DOWN）+ 同卡蓝牙（USB `8087:0aa7`） |
| **其他外设** | Logitech Bolt 接收器（`046d:c548`）、ASRock LED Controller、QinHeng USB Hub |

## 二、 主板接口详解 (华擎 AMD B550M-ITXac)

### 2.1 后置 I/O 接口
- **视频输出**：1 x HDMI 接口, 1 x DisplayPort 1.4 接口
- **USB 接口**：
  - 4 x USB 3.2 Gen1 Type-A 接口 (5Gbps)
  - 2 x USB 2.0 Type-A 接口 (包含 1 个 BIOS 闪回专用接口)
- **网络接口**：1 x RJ-45 千兆网卡接口（手册标 Intel I219-V；系统实测为 Realtek RTL8111/8168）
- **无线模块**：1 x Wi-Fi 5 (802.11ac) + 蓝牙 4.2 天线接口 (Intel 3168)
- **音频接口**：3 x HD 音频插孔 (支持 5.1 声道，Realtek ALC892 编解码器)
- **其他**：1 x PS/2 键鼠通用接口

### 2.2 内部接口与插槽
- **扩展插槽**：1 x PCIe 3.0 x16 插槽 (由于使用 5600G，带宽运行在 PCIe 3.0)
- **存储接口**：
  - 1 x M.2 插槽 (位于正面，PCIe 4.0 x4，由于 5600G 限制实际运行在 PCIe 3.0 x4)
  - 1 x M.2 插槽 (位于背面，PCIe 3.0 x2，用于芯片组通道)
  - 4 x SATA3 6Gbps 数据接口 (支持 RAID 0/1/10)
- **内存插槽**：2 x DDR4 DIMM 插槽 (支持双通道，最高频率视CPU内存控制器而定)
- **风扇接口**：1 x 4-pin CPU 风扇接口, 2 x 4-pin 机箱/系统风扇接口
- **前置面板接口**：
  - 1 x USB 3.2 Gen1 接针 (支持 2 个额外 USB 3.2 Gen1 接口)
  - 2 x USB 2.0 接针 (支持 4 个额外 USB 2.0 接口)
  - 前置音频接针
  - 机箱开机/重启/指示灯接针
- **供电接口**：24-pin ATX 主供电接口, 8-pin CPU 供电接口

---

## 三、 软件与存储配置

### 3.1 操作系统与运行环境

- **系统名称**：Ubuntu 26.04.1 LTS（Resolute Raccoon），由 26.04 升级到 26.04.1
- **当前内核**：`7.0.0-48-generic`（运行中）
- **已安装内核**：`7.0.0-48-generic`、`7.0.0-56-generic`（`linux-image-generic` 已指向 56，**待重启后生效**）
- **分区方式**：GPT 分区表 + LVM（卷组 `vg`）
- **默认启动目标**：`graphical.target`
- **桌面环境**：Budgie（Wayland 会话 `budgie-desktop`，另有 `labwc`、`lightdm-xsession`）；gdm/lightdm/xrdp/vnc 服务均未激活，当前在 tty1 上运行图形会话（`budgie-panel`、Firefox 在运行）
- **显示输出**：DP-1 / DP-2 / HDMI-A-1 全部 `disconnected`（无物理显示器，无头运行）
- **远程访问**：SSH（22）、ToDesk（常驻）、RustDesk 1.5.5（`*:21118` 监听）
- **启动时间**：2026-12-24 22:53:42（采集时已连续运行约 3 天 9 小时）

### 3.2 磁盘与 LVM 布局

物理盘：`/dev/nvme0n1`（WD Blue SN570 1TB，931.5GiB）

| 分区 / LV | 大小 | 类型 | 挂载点 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| `nvme0n1p1` | 1G | vfat | `/boot/efi` | UUID `F8CC-A3E9` |
| `nvme0n1p2` | 2G | ext4 | `/boot` | UUID `ba15ff22-35e6-4a78-8da9-45904974ba15` |
| `nvme0n1p3` | 928.5G | LVM2 PV | — | 卷组 `vg` |
| `vg/lv_root` | 200G | ext4（快照卷） | `/` | UUID `c2ba74c3-044a-4b78-a50d-7ba327eeb33f` |
| `vg/lv_root-real` | 200G | LVM | — | root 源卷（被 `lv_root` 快照引用） |
| `vg/root_snapshot` | 200G | ext4（快照） | — | 与 root 同一文件系统 UUID |
| `vg/root_snapshot-cow` | 200G | LVM（COW） | — | 快照写时复制区 |
| `vg/lv_home` | 200G | ext4 | `/home` | UUID `bd81990e-9a6b-4241-94ea-737a9e92de2d` |
| `vg/lv_data` | 50G | ext4 | `/data` | 由旧版 528.5G 缩容而来，当前基本为空（含 `lost+found`） |
| `vg/lv_comfyui` | 214.5G | ext4 | `/comfyui` | **新增 LV**，存放 ComfyUI 及模型（`/comfyui/ComfyUI`） |
| `vg/lv_swap` | 64G | swap | `[SWAP]` | **新增 LV**，替代旧版 8G swap |

> **注意**：LVM 中存在 root 快照链（`lv_root-real` / `lv_root` / `root_snapshot` / `root_snapshot-cow`），`lsblk` 中多个卷显示 200G 属于快照共享源卷，并非重复占满 928.5G 物理空间。`cpw` 无 root 权限，无法执行 `lvs` 查看精确分配；需要核对剩余空间时请用 `sudo lvs -a -o lv_name,lv_size,lv_attr,data_percent`（需管理员密码）。
> `fstab` 中 `/`、`/home`、`/data` 通过 `dm-uuid` 挂载，`/boot`、`/boot/efi`、`/comfyui`、swap 通过 UUID 挂载。

### 3.3 系统信息（采集输出）

```console
cpw@ubuntupc:~$ uname -a
Linux ubuntupc 7.0.0-48-generic #48-Ubuntu SMP PREEMPT_DYNAMIC Wed Dec  2 13:12:37 UTC 2026 x86_64 GNU/Linux

cpw@ubuntupc:~$ cat /etc/os-release
PRETTY_NAME="Ubuntu 26.04.1 LTS"
NAME="Ubuntu"
VERSION_ID="26.04"
VERSION="26.04.1 LTS (Resolute Raccoon)"
VERSION_CODENAME=resolute
ID=ubuntu
ID_LIKE=debian
UBUNTU_CODENAME=resolute
LOGO=ubuntu-logo

cpw@ubuntupc:~$ hostnamectl
 Static hostname: ubuntupc
       Icon name: computer-desktop
         Chassis: desktop 🖥️
      Machine ID: d9131cc719254c93a3047259145040df
         Boot ID: bec4bc6b455540a8a76ba33047d8cfc7
Operating System: Ubuntu 26.04.1 LTS
          Kernel: Linux 7.0.0-48-generic
    Architecture: x86-64
 Hardware Vendor: ASRock
  Hardware Model: B550M-ITX/ac
Firmware Version: P3.90
   Firmware Date: Wed 2025-10-01
```

```console
cpw@ubuntupc:~$ lscpu | grep -E "Architecture|CPU\(s\)|Model name|Thread|Core\(s\) per socket|Socket|Stepping|MHz|L3|Virtualization"
Architecture:                x86_64
CPU(s):                      12
On-line CPU(s) list:         0-11
Vendor ID:                   AuthenticAMD
  Model name:                AMD Ryzen 5 5600G with Radeon Graphics
    Thread(s) per core:      2
    Core(s) per socket:      6
    Socket(s):               1
    Stepping:                0
    Frequency boost:         enabled
    CPU(s) scaling MHz:      90%
    CPU max MHz:             4465.9731
    CPU min MHz:             403.5520
    BogoMIPS:                7785.29
    L3 cache:                16 MiB (1 instance)
  Virtualization:            AMD-V
  NUMA node(s):              1
```

```console
cpw@ubuntupc:~$ lspci -nn | grep -Ei "vga|3d|display|audio|ethernet|network|nvme"
03:00.0 Ethernet controller: Realtek Semiconductor Co., Ltd. RTL8111/8168/8211/8411 PCI Express Gigabit Ethernet Controller [10ec:8168] (rev 15)
04:00.0 Network controller: Intel Corporation Dual Band Wireless-AC 3168NGW [Stone Peak] [8086:24fb] (rev 10)
05:00.0 Non-Volatile memory controller: Sandisk Corp SanDisk Ultra 3D / WD Blue SN570 NVMe SSD [15b7:501a]
06:00.0 VGA compatible controller: AMD/ATI Cezanne [Radeon Vega Series / Radeon Vega Mobile Series] [1002:1638] (rev c9)
06:00.1 Audio device: AMD/ATI Renoir/Cezanne HDMI/DP Audio Controller [1002:1637]
06:00.6 Audio device: AMD Ryzen HD Audio Controller [1022:15e3]
```

```console
cpw@ubuntupc:~$ cat /proc/cmdline
BOOT_IMAGE=/vmlinuz-7.0.0-48-generic root=/dev/mapper/vg-lv_root ro crashkernel=2G-4G:320M,4G-32G:512M,32G-64G:1024M,64G-128G:2048M,128G-:4096M
```

### 3.4 内存、存储与温度

```console
cpw@ubuntupc:~$ free -m
               total        used        free      shared  buff/cache   available
Mem:           30943        5618       15710          62        9915       25325
Swap:          65535           0       65535
```

```console
cpw@ubuntupc:~$ df -hT -x tmpfs -x devtmpfs -x squashfs
Filesystem                Type      Size  Used Avail Use% Mounted on
/dev/mapper/vg-lv_root    ext4      196G   30G  156G  17% /
efivarfs                  efivarfs  128K   10K  114K   9% /sys/firmware/efi/efivars
/dev/nvme0n1p2            ext4      2.0G  149M  1.7G   9% /boot
/dev/mapper/vg-lv_comfyui ext4      211G   12G  189G   6% /comfyui
/dev/mapper/vg-lv_data    ext4       49G  2.1M   46G   1% /data
/dev/mapper/vg-lv_home    ext4      196G   23G  164G  12% /home
/dev/nvme0n1p1            vfat      1.1G  6.4M  1.1G   1% /boot/efi
```

```console
cpw@ubuntupc:~$ lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
NAME                 SIZE TYPE FSTYPE      MOUNTPOINTS
nvme0n1            931.5G disk
├─nvme0n1p1            1G part vfat        /boot/efi
├─nvme0n1p2            2G part ext4        /boot
└─nvme0n1p3        928.5G part LVM2_member
  ├─vg-lv_root-real   200G lvm
  │ ├─vg-lv_root      200G lvm  ext4        /
  │ └─vg-root_snapshot
  │                  200G lvm  ext4
  ├─vg-root_snapshot-cow
  │                  200G lvm
  │ └─vg-root_snapshot
  │                  200G lvm  ext4
  ├─vg-lv_swap         64G lvm  swap        [SWAP]
  ├─vg-lv_home        200G lvm  ext4        /home
  ├─vg-lv_data         50G lvm  ext4        /data
  └─vg-lv_comfyui   214.5G lvm  ext4        /comfyui
```

```console
cpw@ubuntupc:~$ swapon --show
NAME      TYPE      SIZE USED PRIO
/dev/dm-4 partition  64G   0B   -1

# sensors（采集时）
Tctl:        +69.4°C      # CPU
Composite:   +46.9°C      # NVMe
temp1:       +47.0°C      # 虚拟设备
```

### 3.5 网络配置

```console
cpw@ubuntupc:~$ ip -br a
lo               UNKNOWN        127.0.0.1/8 ::1/128
enp3s0           UP             192.168.1.114/24 2409:8a00:78f0:6530:e246:c6e6:f03b:c262/64 2409:8a00:78f0:6530:9e6b:ff:fe15:ea8f/64 fe80::9e6b:ff:fe15:ea8f/64
wlp4s0           DOWN
docker0          DOWN           172.17.0.1/16
br-fcde8db12ed7  UP             172.18.0.1/16 fe80::40c:c2ff:fe6b:3487/64
```

| 项目 | 值 |
| :--- | :--- |
| 主机名 | `ubuntupc` |
| 有线网卡 | `enp3s0`，DHCP 获取 `192.168.1.114/24` |
| 默认网关 / DNS | `192.168.1.1` |
| IPv6 | 公网 `2409:8a00:...` 前缀 + 链路本地地址 |
| 无线 | `wlp4s0` 未启用（DOWN） |
| Docker 网络 | `docker0` 172.17.0.1/16（DOWN）；`br-fcde8db12ed7` 172.18.0.1/16（UP，LiteLLM 容器在用） |

> **IP 漂移提示**：`enp3s0` 由 DHCP 分配，曾在 2026-12-16 变为 `192.168.1.40`，2026-12-28 实测已回到 `192.168.1.114`。`D:\DevelopTools\TerminalMCP\hosts.json` 已同步改回 `.114`；若连接超时先核对当前 IP。

### 3.6 监听端口与常驻服务

| 端口 | 绑定 | 进程 / 用途 |
| :--- | :--- | :--- |
| 22 | 0.0.0.0 / :: | `sshd`（密钥登录 `cpw`） |
| 4000 | 0.0.0.0 / :: | LiteLLM API（Docker 容器 `/app/.venv/bin/litellm --config /app/config.yaml --port 4000`，带 PostgreSQL 后端；未带 key 访问返回 401） |
| 21118 | `*` | RustDesk 1.5.5 |
| 5432 | 127.0.0.1 | PostgreSQL（LiteLLM 后端） |
| 35600 / 37600 | 127.0.0.1 | ToDesk |
| 20241 | 127.0.0.1 | 未识别本地服务 |
| 53 | 127.0.0.53 / 127.0.0.54 | systemd-resolved 本地 DNS |

- **Docker**：`cpw` 当前无权访问 `docker.sock`（`permission denied`），`docker ps` 需 `sudo`；从进程表可见 LiteLLM 容器及 postgres 会话。
- **ComfyUI**：位于 `/comfyui/ComfyUI`，日志 `/comfyui/comfyui.log`，但 pid 文件 `/comfyui/comfyui.pid`（281585）对应的进程**当前未运行**，端口未监听。
- **图形会话**：`budgie-panel`（约 1.9GB RSS）、`firefox` 在 tty1 会话中运行，说明无头图形桌面仍在使用。
- **资源占用（采集时）**：内存已用 5.5Gi / 可用 24Gi；根分区 30G / 196G（17%）；load ≈ 1.1。

### 3.7 相对 ServerInfo_3（2026-10-16）的主要变化

1. **系统小版本升级**：Ubuntu 26.04 → **26.04.1 LTS**；内核 `7.0.0-29` → 运行中 **`7.0.0-48`**，且已安装 **`7.0.0-56`** 待重启切换。
2. **存储布局大改**：
   - `/data` 从 528.5G 缩为 **50G**（几乎空）；
   - 新增 **`/comfyui` 214.5G LV**（ComfyUI 落在此处）；
   - 新增 **64G swap LV**（原 8G swap 取消）；
   - 出现 **root 的 LVM 快照链**（`lv_root-real` / `root_snapshot` / `root_snapshot-cow`），`/` 仍为 200G、UUID 未变。
3. **新增 Docker / LiteLLM 服务**：4000 端口 LiteLLM API + PostgreSQL，Docker 网桥 172.18.0.1/16。
4. **远程与桌面**：ToDesk、RustDesk 1.5.5 常驻；无物理显示器连接，Budgie 会话无头运行。
5. **网络**：DHCP 地址在 `.40` 与 `.114` 间漂移，当前 `192.168.1.114`；IPv6 正常。
6. **硬件未变**：主板、CPU、32GB 内存、WD SN570 1TB 均与旧版一致；**未加装独立显卡**。
