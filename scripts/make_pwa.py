#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 www 加 PWA 支持：manifest + 图标 + apple 主屏幕标签。
这样手机 Safari 打开「添加到主屏幕」后，就有独立图标、全屏无地址栏、可离线。"""
import os, re, sys, io, shutil
sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace")

WWW = r"D:\HunkHaven\ios\HunkHaven\www"
W11 = os.path.join(WWW, "world-1113")
INDEX = os.path.join(W11, "index.html")

# 1) 从宣传图生成图标
art = os.path.join(W11, "game", "ui", "title-art", "title-e3-1536.webp")
if not os.path.exists(art):
    art = os.path.join(W11, "game", "ui", "title-art", "title-e3-960.webp")

try:
    from PIL import Image
    has_pil = True
except ImportError:
    has_pil = False
    print("没有 Pillow，跳过图标生成（pip install pillow）")

if has_pil and os.path.exists(art):
    im = Image.open(art).convert("RGB")
    print(f"源图 {im.size}")
    # 居中裁成正方形再缩放
    w, h = im.size
    side = min(w, h)
    left = (w - side) // 2
    top = max(0, (h - side) // 2)
    sq = im.crop((left, top, left + side, top + side))
    for size in (192, 512):
        out = os.path.join(W11, f"icon-{size}.png")
        sq.resize((size, size), Image.LANCZOS).save(out, "PNG", optimize=True)
        print(f"  icon-{size}.png  {os.path.getsize(out)//1024} KB")
    # iOS 需要不透明、无圆角的 180
    out = os.path.join(W11, "apple-touch-icon.png")
    sq.resize((180, 180), Image.LANCZOS).save(out, "PNG", optimize=True)
    print(f"  apple-touch-icon.png  {os.path.getsize(out)//1024} KB")
else:
    print("跳过图标")

# 2) 写 manifest
manifest = {
    "name": "Hunk Haven 暖汐岛",
    "short_name": "Hunk Haven",
    "description": "暖汐岛上的种田与恋爱日常",
    "start_url": "./",
    "scope": "./",
    "display": "fullscreen",
    "display_override": ["fullscreen", "standalone"],
    "orientation": "any",
    "background_color": "#2b1d12",
    "theme_color": "#2b1d12",
    "lang": "zh-CN",
    "icons": [
        {"src": "icon-192.png", "sizes": "192x192", "type": "image/png", "purpose": "any"},
        {"src": "icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "any"},
        {"src": "icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"},
    ],
}
import json
mp = os.path.join(W11, "manifest.webmanifest")
open(mp, "w", encoding="utf-8").write(json.dumps(manifest, ensure_ascii=False, indent=1))
print(f"manifest.webmanifest 写好 {os.path.getsize(mp)} B")

# 3) 注入 head 标签（幂等，先去掉旧的）
html = open(INDEX, encoding="utf-8").read()
if "wt-pwa-injected" not in html:
    inject = """<!-- wt-pwa-injected -->
<link rel="manifest" href="manifest.webmanifest">
<link rel="apple-touch-icon" href="apple-touch-icon.png">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<meta name="apple-mobile-web-app-title" content="Hunk Haven">
<meta name="theme-color" content="#2b1d12">
<!-- /wt-pwa-injected -->
"""
    html = html.replace("</head>", inject + "</head>", 1)
    open(INDEX, "w", encoding="utf-8").write(html)
    print("已把 PWA 标签注入 index.html")
else:
    print("PWA 标签已存在，跳过")

# 4) 自检
print("\n自检：")
for f in ("manifest.webmanifest", "apple-touch-icon.png", "icon-192.png", "icon-512.png"):
    p = os.path.join(W11, f)
    print(f"  {'OK  ' if os.path.exists(p) else 'MISS'}  world-1113/{f}")
print(f"\nindex.html 现在 {os.path.getsize(INDEX)} B")
