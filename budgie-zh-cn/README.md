# Budgie 桌面中文化（zh_CN）

**主机**：`192.168.1.114`（ubuntupc，用户 `cpw`），Ubuntu 26.04.1 / Budgie 10.10.2 纯 Wayland（labwc + wayvnc）
**生成时间**：2026-12-10

## 为什么要自己造翻译

Budgie 10.10 上游**根本没有简体中文**。`budgie-core` 包里带了 240 种语言的
`budgie-desktop.mo`，唯独没有 `zh_CN`；而 Ubuntu 的 `/etc/dpkg/dpkg.cfg.d`
里还有一条 `path-exclude=/usr/share/locale/*/LC_MESSAGES/*.mo`，把包里
其他语言的翻译也一起排除了。所以不自己补，Budgie 自己的界面永远英文。

实测证据：

```
$ LANG=zh_CN.UTF-8 gettext -d budgie-desktop "Appearance"
Appearance                    # 原样返回，说明该域无中文条目
$ ls /usr/share/locale/zh_CN/LC_MESSAGES/*.mo | wc -l
0                             # 中文 .mo 一个都没装
```

## 文件说明

| 文件 | 作用 |
|---|---|
| `zh_catalog.py` | **词条表（单一事实源）**，498 条 `英文 msgid → 中文`。改词只改这里 |
| `build.py` | 由词条表生成 `budgie-zh.po`，再调 `msgfmt` 编译 `budgie-desktop.mo` |
| `budgie-zh.po` | 当前成品 PO（可直接交给 Poedit / Weblate 等工具校对） |
| `install.sh` | 把 mo 装到 5 个 gettext 域 + 给控制中心打中文软链接 |
| `restart-session.sh` | 重建 Budgie 会话（会话有孤儿坑，必须按顺序来） |

装到 5 个域的原因：`budgie-panel` 二进制里同时引用了 `budgie-desktop`、
`budgie-desktop-settings`、`budgie`、`budgie-panel` 四个域，桌面右键菜单
（`org.buddiesofbudgie.budgie-desktop-view`）又用独立域，一份内容铺全，避免猜错。

## 流程

```bash
# 1. 改词条（可选）
vim zh_catalog.py

# 2. 生成 po + mo（需要 msgfmt: sudo apt install -y gettext）
python3 build.py

# 3. 安装
sudo bash install.sh

# 4. 生效（会短暂断开 VNC 画面，约 20 秒）
bash restart-session.sh
```

## 语言环境的分离设计

GUI 中文、终端英文，靠两套互不干扰的设置：

| 场景 | 语言 | 载体 |
|---|---|---|
| 图形会话（面板/菜单/设置/右键） | `zh_CN.UTF-8` | `budgie-physical.service` 的 `Environment=` + `~/.config/environment.d/99-gui-lang.conf` |
| 终端命令 | `C.UTF-8` / `LANGUAGE=en` | `/etc/bash.bashrc` 与 `~/.bashrc` 里的 `if [ -t 0 ] && [ -t 1 ]` 守卫 |
| home 与目录名 | 英文不变 | `~/.config/user-dirs.locale` = `en_US` |

**坑点**：Debian 的 bash 编译时带 `SYS_BASHRC`，**非交互也会读 `/etc/bash.bashrc`**，
而 budgie-session 是用登录 shell 拉起面板的。所以英文设置必须用 `[ -t 0 ] && [ -t 1 ]`
守卫，否则面板、设置、wayvnc 全被压成英文（这个坑实际踩过）。

## 已知限制

- 主题名（`mate`、`Adwaita`）、品牌名（Firefox、Fcitx 5、Raven、Budgie）保持英文，属于不该翻的。
- 从终端里 `budgie-desktop-settings &` 拉起的 GUI 应用会跟终端走英文；
  要中文就 `LANG=zh_CN.UTF-8 budgie-desktop-settings &`。面板/菜单点开的不受影响。
- 自建 mo 放在 `/usr/share/locale/zh_CN/LC_MESSAGES/`，**无 dpkg 包拥有**，
  `apt upgrade` 不会覆盖；但 Budgie 升级后**新增**的字符串会回落英文，需要往
  `zh_catalog.py` 补条目后重编。
- 上游若某天补了正式 zh_CN 翻译，删掉这 5 个 mo 即可让位给官方版本。

## 回滚

```bash
sudo rm -f /usr/share/locale/zh_CN/LC_MESSAGES/budgie*.mo \
            /usr/share/locale-langpack/zh_CN/LC_MESSAGES/budgie*.mo \
            /usr/share/locale/zh_CN/LC_MESSAGES/org.buddiesofbudgie.budgie-desktop-view.mo
# 恢复全英文界面：把 /etc/default/locale 改成 LANG=en_US.UTF-8 后重建会话
```
