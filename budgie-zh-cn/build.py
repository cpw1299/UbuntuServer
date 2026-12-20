#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""由 zh_catalog.py 生成 budgie-zh.po，并编译出 budgie-desktop.mo

用法：
    python3 build.py

依赖：msgfmt（apt install gettext）。ubuntu 默认没装。
"""

import json
import os
import shutil
import subprocess
import sys

from zh_catalog import ZH, HEADER

HERE = os.path.dirname(os.path.abspath(__file__))
PO = os.path.join(HERE, "budgie-zh.po")
MO = os.path.join(HERE, "budgie-desktop.mo")


def q(s):
    """按 PO 的 C 字符串规则转义（强调不转成 \\uXXXX）"""
    return json.dumps(s, ensure_ascii=False)


def write_po(path):
    lines = ['msgid ""', 'msgstr ""']
    for part in HEADER.strip("\n").split("\n"):
        lines[-1] += "\n" + q(part + "\n")
    lines.append("")
    for k, v in sorted(ZH.items()):
        lines.append("msgid " + q(k))
        lines.append("msgstr " + q(v))
        lines.append("")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))


def main():
    if not ZH:
        sys.exit("zh_catalog.py 里没有词条")
    write_po(PO)
    print(f"PO  -> {PO}  ({len(ZH)} 条)")

    msgfmt = shutil.which("msgfmt")
    if not msgfmt:
        sys.exit("找不到 msgfmt，先 `sudo apt install -y gettext`")
    r = subprocess.run([msgfmt, "-o", MO, PO], capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stderr, file=sys.stderr)
        sys.exit("msgfmt 编译失败")
    print(f"MO  -> {MO}  ({os.path.getsize(MO)} bytes)")
    print("下一步：sudo bash install.sh")


if __name__ == "__main__":
    main()
