#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""跨平台全量拉取 hunkhaven.com 的静态资源（给 GitHub Actions 用）。

仓库里只存脚本和 Swift 源码，Actions 运行时现场下载 325 MB 资源，
避免把 www/ 提交进 git。

用法：
    python tools/fetch_all.py [--out ios/HunkHaven/www]

流程：
    1. 抓 world-1113/index.html
    2. 从 game/ui/diagnostic-resource-paths.mjs 的 RESOURCE_PATHS 拿到全站清单（约 4526 条）
    3. 并发下载 + 内容校验（拦截 SPA 回退页）
    4. 再补 lang 包 / AI 人设 / BGM / CG 这些清单外的动态资源
"""
import os, sys, re, json, argparse, hashlib, urllib.request, urllib.error
from concurrent.futures import ThreadPoolExecutor, as_completed

SITE = "https://hunkhaven.com/"
UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
FALLBACK_MARKERS = (b'location.replace("world-1113/"', "正在进入 Hunk Haven".encode("utf-8"))

def fetch(url, timeout=60, retries=3):
    last = None
    for _ in range(retries):
        try:
            req = urllib.request.Request(url, headers={
                "User-Agent": UA,
                "Referer": SITE + "world-1113/",
                "Accept": "*/*",
                "Accept-Encoding": "identity",
            })
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read(), r.headers.get("Content-Type", "")
        except Exception as e:
            last = e
    raise last if last else RuntimeError("fetch failed")

def is_fallback(data, content_type, rel):
    if rel.endswith(".html"):
        return False
    if any(m in data[:3000] for m in FALLBACK_MARKERS):
        return True
    return "text/html" in content_type and len(data) < 1000

def save(root, rel, data):
    dest = os.path.join(root, rel.replace("/", os.sep))
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with open(dest, "wb") as f:
        f.write(data)
    return dest

def get_resource_paths():
    """从诊断模块里抽出全站清单"""
    url = SITE + "world-1113/game/ui/diagnostic-resource-paths.mjs"
    data, _ = fetch(url)
    txt = data.decode("utf-8", "replace")
    i = txt.find("RESOURCE_PATHS")
    j = txt.find('JSON.parse("', i) + len('JSON.parse("')
    k = txt.find('")', j)
    if i < 0 or j < len('JSON.parse("') - 1 or k < 0:
        raise RuntimeError("没在 diagnostic-resource-paths.mjs 里找到 RESOURCE_PATHS")
    blob = txt[j:k].replace('\\"', '"').replace("\\\\", "\\")
    return json.loads(blob)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join("ios", "HunkHaven", "www"))
    ap.add_argument("--jobs", type=int, default=16)
    ap.add_argument("--skip-existing", action="store_true")
    args = ap.parse_args()
    root = args.out
    os.makedirs(root, exist_ok=True)

    print(f"目标目录 {os.path.abspath(root)}")
    print("[1/5] 抓入口页")
    html, _ = fetch(SITE + "world-1113/")
    save(root, "world-1113/index.html", html)
    print(f"      {len(html)} B")

    print("[2/5] 读全站资源清单")
    try:
        paths = get_resource_paths()
        print(f"      {len(paths)} 条")
    except Exception as e:
        print(f"      失败({e})，退回到只抓 prefetch 清单")
        paths = []

    if paths:
        # prefetch.json 里的条目是相对站点根的完整路径，一并并入
        try:
            pf, _ = fetch(SITE + "world-1113/prefetch.json")
            save(root, "world-1113/prefetch.json", pf)
            pfj = json.loads(pf)
            extra = set()
            for lst in (pfj.get("regions") or {}).values():
                for x in lst:
                    u = x.get("u", "")
                    if u and not u.endswith("/"):
                        extra.add(u)
            paths = sorted(set(paths) | extra)
            print(f"      并入 prefetch 后 {len(paths)} 条")
        except Exception as e:
            print(f"      prefetch 读取失败: {e}")

    print(f"[3/5] 并发下载（{args.jobs} 线程）")
    ok = skip = fail = fake = 0
    failed = []
    total_bytes = 0

    def work(rel):
        dest = os.path.join(root, rel.replace("/", os.sep))
        if args.skip_existing and os.path.exists(dest) and os.path.getsize(dest) > 0:
            return ("skip", rel, 0)
        try:
            data, ct = fetch(SITE + rel)
        except Exception as e:
            return ("fail", rel, str(e)[:60])
        if is_fallback(data, ct, rel):
            return ("fake", rel, 0)
        save(root, rel, data)
        return ("ok", rel, len(data))

    done = 0
    with ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = {ex.submit(work, p): p for p in paths}
        for f in as_completed(futs):
            st, rel, extra = f.result()
            done += 1
            if st == "ok":
                ok += 1; total_bytes += extra
            elif st == "skip":
                skip += 1
            elif st == "fake":
                fake += 1
            else:
                fail += 1; failed.append((rel, extra))
            if done % 200 == 0:
                print(f"      {done}/{len(paths)}  ok={ok} skip={skip} fail={fail} fake={fake}  {total_bytes/1024/1024:.0f} MB")

    print(f"      完成 ok={ok} skip={skip} fail={fail} fake={fake}  {total_bytes/1024/1024:.1f} MB")
    for rel, e in failed[:15]:
        print(f"        FAIL {rel}  {e}")

    print("[4/6] 补清单外的动态资源")
    dyn = []
    for loc in ("en", "zh-Hant", "ja", "ko"):
        dyn.append(f"world-1113/game/i18n/{loc}.json")
    for who in ("caleb", "grant", "liam", "jun", "hank", "theo"):
        dyn.append(f"world-1113/game/content/personas/{who}.md")
    dyn += ["world-1113/game/audio/bgm/manifest.json", "world-1113/game/cg/art/manifest.json"]
    dyn_ok = 0
    for rel in dyn:
        try:
            data, ct = fetch(SITE + rel)
            if is_fallback(data, ct, rel):
                continue
            save(root, rel, data)
            dyn_ok += 1
        except Exception:
            pass
    print(f"      {dyn_ok}/{len(dyn)}")

    # CSS 里 url() 引用的资源（字体等）不在 RESOURCE_PATHS 清单里，必须单独扫
    print("[4b/6] 扫 CSS 里的 url() 引用")
    css_urls = set()
    for r, d, fs in os.walk(root):
        for f in fs:
            if not f.endswith(".css"):
                continue
            try:
                txt = open(os.path.join(r, f), encoding="utf-8", errors="replace").read()
            except Exception:
                continue
            rel_dir = os.path.relpath(r, root).replace("\\", "/")
            for m in re.finditer(r"""url\(\s*['"]?([^'")]+)['"]?\s*\)""", txt):
                u = m.group(1).strip()
                if u.startswith("data:") or u.startswith("http"):
                    continue
                # 相对 CSS 所在目录解析成站点根相对路径
                joined = os.path.normpath(os.path.join(rel_dir, u)).replace("\\", "/")
                css_urls.add(joined)
    css_ok = 0
    for rel in sorted(css_urls):
        dest = os.path.join(root, rel.replace("/", os.sep))
        if os.path.exists(dest):
            continue
        try:
            data, ct = fetch(SITE + rel)
            if is_fallback(data, ct, rel):
                continue
            save(root, rel, data)
            css_ok += 1
        except Exception:
            pass
    print(f"      找到 {len(css_urls)} 条引用，新下载 {css_ok}")

    # 内容寻址别名 /h/<hash>：浏览器会按这类路径请求行走动画模块和构建产物
    print("[4c/6] 补 /h/ 内容寻址别名")
    EXTRA_ALIASES = [
        "h/a680ddf82cb264ba.woff2", "h/2863d0dfc1c30a1c.woff2", "h/840349440fe959a1.woff2",
        "h/8d6897582fa9c58b.woff2", "h/a390db2116d5e814.woff2", "h/4360d3f19843d50f.woff2",
        "h/44a3e596e7e0adac.bin", "h/54871afe416f3fee.mjs",
        "h/8b3513a51e10f596.json", "h/92e3a96073f49b84.json", "h/6d72ddf1c0c8624f.json",
    ]
    alias_ok = 0
    for rel in EXTRA_ALIASES:
        dest = os.path.join(root, rel.replace("/", os.sep))
        if os.path.exists(dest):
            continue
        try:
            data, ct = fetch(SITE + rel)
            if is_fallback(data, ct, rel):
                continue
            save(root, rel, data)
            alias_ok += 1
        except Exception:
            pass
    print(f"      {alias_ok}/{len(EXTRA_ALIASES)}")

    print("[5/6] 关键文件自检")
    must = [
        "world-1113/index.html",
        "world-1113/shell.js",
        "world-1113/game/content/index.js",
        "world-1113/game/places.json",
        "world-1113/map-regions.json",
        "h/a680ddf82cb264ba.woff2",
        "homestead-hd2d-1113/index.html",
        "interiors-hd2d-1114/index.html",
        "cast-walk-web-1121/manifest.json",
    ]
    bad = 0
    for m in must:
        p = os.path.join(root, m.replace("/", os.sep))
        exists = os.path.exists(p)
        if not exists:
            bad += 1
        print(f"      {'OK  ' if exists else 'MISS'}  {m}")

    n = tot = 0
    for r, d, fs in os.walk(root):
        for f in fs:
            n += 1; tot += os.path.getsize(os.path.join(r, f))
    print(f"\nwww: {n} 个文件 / {tot/1024/1024:.1f} MB")
    if bad:
        print(f"!! {bad} 个必需文件缺失，编译会失败")
        sys.exit(1)
    print("资源就绪")

if __name__ == "__main__":
    main()
