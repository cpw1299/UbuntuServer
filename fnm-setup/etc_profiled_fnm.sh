# /etc/profile.d/fnm.sh

# 1. 设置 FNM 数据目录（用于存放多版本 Node 及其全局包）
export FNM_DIR="/opt/fnm"

# 2. 设置 Node.js 官方分发镜像（国内推荐使用淘宝/阿里云镜像）
export FNM_NODE_DIST_MIRROR="https://npmmirror.com/mirrors/node"
# 淘宝系  https://npmmirror.com/mirrors/node/
# 阿里云  https://mirrors.aliyun.com/nodejs-release/
# 华为云  https://mirrors.huaweicloud.com/nodejs/
# 清华大学  https://mirrors.tuna.tsinghua.edu.cn/nodejs-release/
# 腾讯云  https://mirrors.cloud.tencent.com/nodejs-release/

# 3. 设置日志级别为静默（减少日常输出干扰）
export FNM_LOGLEVEL="quiet"

# 4. 设置系统架构（可选，通常不需要，默认自动检测）
# export FNM_ARCH="x64"

# 5. 确保 fnm 二进制文件所在的目录在 PATH 中
# （如果你是通过包管理器安装的，通常已经在 /usr/local/bin 或 /usr/bin 中）
# export PATH="/usr/local/bin:$PATH"

# 6. 初始化 fnm 环境
# --shell bash: 指定当前 shell 环境
# --use-on-cd: 进入包含 .nvmrc 或 .node-version 的目录时自动切换版本
# --resolve-engines: 解析 package.json 中的 engines.node 字段
# --corepack-enabled: 启用 corepack 支持
# --version-file-strategy recursive: 向上层目录递归查找版本文件
eval "$(fnm env --use-on-cd --shell bash --resolve-engines --corepack-enabled --version-file-strategy recursive)"
