#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把抓下来的站点镜像同步成 iOS app 的 www 资源目录。

用法：python ios/scripts/sync_www.py [--clean]

说明：
  /h/<hash>.<ext> 是内容寻址别名目录。虽然内容与原文件重复，但**必须保留**——
  实测浏览器会通过别名路径请求角色行走动画模块（/h/<hash>.mjs）。
  缺了会让 cast-walk 加载失败，区域里的人物退化成程序小人格子。
  代价约 17 MB，换零风险。
"""
import os, sys, shutil

SRC = r"D:\HunkHaven\raw"
DST = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "HunkHaven", "www")

def main():
    clean = "--clean" in sys.argv
    if clean and os.path.isdir(DST):
        print(f"清理 {DST}")
        shutil.rmtree(DST)
    os.makedirs(DST, exist_ok=True)

    copied = same = 0
    for root, dirs, files in os.walk(SRC):
        rel_root = os.path.relpath(root, SRC)
        if rel_root == ".":
            rel_root = ""
        for f in files:
            src = os.path.join(root, f)
            rel = os.path.join(rel_root, f) if rel_root else f
            dst = os.path.join(DST, rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            if os.path.exists(dst) and os.path.getsize(dst) == os.path.getsize(src):
                same += 1
                continue
            shutil.copy2(src, dst)
            copied += 1

    total = n = 0
    for root, dirs, files in os.walk(DST):
        for f in files:
            total += os.path.getsize(os.path.join(root, f)); n += 1

    print(f"同步完成：{n} 个文件 / {total/1024/1024:.1f} MB")
    print(f"  新复制 {copied} / 已一致 {same}")

    must = [
        "world-1113/index.html",
        "world-1113/shell.js",
        "world-1113/game/content/index.js",
        "world-1113/game/i18n/zh-Hant.json",
        "h/a680ddf82cb264ba.woff2",              # shell.css 引用的主 UI 字体
        "h/54871afe416f3fee.mjs",                # cast-walk 别名，缺了人物变方块
        "homestead-hd2d-1113/index.html",
        "interiors-hd2d-1114/index.html",
        "cast-walk-web-1121/full/caleb-base.webp",
        "voice-pack/zh/caleb/align.json",
        "world-1113/map-regions.json",
        "world-1113/game/places.json",
        "world-1113/prefetch.json",
    ]
    print("\n关键文件自检：")
    ok = True
    for m in must:
        p = os.path.join(DST, m.replace("/", os.sep))
        exists = os.path.exists(p)
        if not exists:
            ok = False
        print(f"  {'OK  ' if exists else 'MISS'}  {m}")
    if not ok:
        print("\n有必需文件缺失，先跑 python resource_audit.py --fetch 补齐再同步")
        sys.exit(1)
    print("\nwww 就绪")

if __name__ == "__main__":
    main()
