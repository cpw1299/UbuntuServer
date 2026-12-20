## X server 虚拟桌面

### TigerVNC：虚拟会话模式（

原理

Xvnc 是一个自成体系的程序：它既是一个 X server（应用以为自己在画一块真屏幕），又是一个 VNC 服务器（把这块"屏幕"的内容通过网络推给客户端）。


#### 安装

```bash
# 1. 装包（Ubuntu 24.04 自带 1.13.x）
sudo apt install tigervnc-standalone-server tigervnc-tools dbus-x11

# 2. 作为普通用户（不要 sudo）设置 VNC 密码
vncpasswd
# 只取前 8 位密码，建议用强密码 + SSH 隧道

# 3. 写 xstartup，告诉 Xvnc 会话里启动 XFCE
cat > ~/.vnc/xstartup <<'EOF'
#!/bin/sh
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
exec startxfce4
EOF
chmod +x ~/.vnc/xstartup
```

unset 两行是关键——不做的话新会话会去抢系统 D-Bus，造成灰屏。


#### 启动一个会话

```bash
vncserver :1 -localhost yes -geometry 1920x1080 -depth 24

# 验证监听在 127.0.0.1:5901
ss -tlnp | grep 5901

# 查看会话列表
vncserver -list
```

强烈建议 -localhost yes——让 VNC 只监听回环，外网/局域网不能直接连 5901，必须通过 SSH 隧道。这样"认证 + 加密"都交给 SSH，VNC 本身密码短（前 8 位）的问题就被隔离了。


#### 配成 systemd 服务

```bash
sudo tee /etc/systemd/system/vncserver@.service <<'EOF'
[Unit]
Description=TigerVNC server on display :%i
After=network.target

[Service]
Type=forking
User=your_user
Group=your_user
WorkingDirectory=/home/your_user
ExecStartPre=-/usr/bin/vncserver -kill :%i
ExecStart=/usr/bin/vncserver :%i -localhost yes -geometry 1920x1080 -depth 24
ExecStop=/usr/bin/vncserver -kill :%i
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

sudo systemctl daemon-reload
sudo systemctl enable --now vncserver@1.service
```


#### 笔记本端连接

```bash
# 先开 SSH 隧道（笔记本上执行）
ssh -N -L 5901:localhost:5901 your_user@<主机IP>
```


## xserver-xorg-video-dummy：给物理 X server 加一块"假显卡"

原理

这个包提供一个叫 dummy 的 X.org 视频驱动。当 Xorg 用 dummy 驱动启动时，它完全绕过 amdgpu，在软件里画一块"虚拟显卡 + 虚拟显示器"。你的 5600G 核显在这个会话里完全不参与渲染，连 glamor（GPU 加速的 2D 后端）都没有。
techoverflow.net

它适用的场景是：你需要一个"真实的、绑定在 :0 上的物理会话"，比如：

xrdp 后端要连一个物理 X 会话（而不是每个 RDP 连接新建虚拟会话）

x11vnc 要镜像一个已存在的 :0 显示

某些应用必须 DISPLAY=:0 才能跑（老 IDE、某些录制软件）

如果你只用 TigerVNC，这个包可以完全不装