#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""一条命令跑完：建 GitHub 仓库 → 推送 → 触发 macOS 编译 → 下载 IPA → 重签。

用法:
    python ios/scripts/push_and_build.py --token <你的PAT>

    # 只要未签名 IPA，不重签：
    python ios/scripts/push_and_build.py --token <PAT> --no-resign

    # 用已有的仓库（不新建）：
    python ios/scripts/push_and_build.py --token <PAT> --repo 用户名/hunkhaven-ios

需要的 token 权限：repo（经典 PAT 勾 repo + workflow，或 Fine-grained 给 Repository/Contents+Actions+Workflows 读写）
"""
import os, sys, io, json, time, base64, argparse, subprocess, urllib.request, urllib.error, zipfile, shutil

sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # ios/
OUT = os.path.join(ROOT, "build")
TOKEN = None

def api(path, method="GET", data=None, raw=False, follow=True):
    url = "https://api.github.com" + path
    req = urllib.request.Request(url, method=method)
    req.add_header("Authorization", "Bearer " + TOKEN)
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "hunkhaven-build")
    body = None
    if data is not None:
        body = json.dumps(data).encode()
        req.add_header("Content-Type", "application/json")
    opener = urllib.request.build_opener() if follow else urllib.request.build_opener(NoRedirect())
    try:
        with opener.open(req, data=body, timeout=60) as r:
            payload = r.read()
            return r.status, dict(r.headers), (payload if raw else json.loads(payload.decode() or "{}"))
    except urllib.error.HTTPError as e:
        payload = e.read()
        try:
            j = json.loads(payload.decode() or "{}")
        except Exception:
            j = {"raw": payload[:300].decode("utf-8", "replace")}
        return e.code, dict(e.headers), j

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def die(msg):
    print(f"\n[失败] {msg}")
    sys.exit(1)

def step(n, total, msg):
    print(f"\n[{n}/{total}] {msg}")

def main():
    global TOKEN
    ap = argparse.ArgumentParser()
    ap.add_argument("--token", required=True)
    ap.add_argument("--repo", default="", help="用户名/仓库名，省略则自动建 hunkhaven-ios")
    ap.add_argument("--name", default="hunkhaven-ios")
    ap.add_argument("--private", action="store_true", help="建私有仓库")
    ap.add_argument("--no-resign", action="store_true")
    ap.add_argument("--timeout", type=int, default=3600, help="等待编译的秒数上限")
    args = ap.parse_args()
    TOKEN = args.token.strip()

    TOTAL = 8 if not args.no_resign else 7

    # 1. 验证 token
    step(1, TOTAL, "验证 GitHub token")
    st, hdr, me = api("/user")
    if st != 200:
        die(f"token 无效或无权限（HTTP {st}）: {me.get('message', me)}")
    login = me["login"]
    scopes = (hdr.get("X-OAuth-Scopes") or "").strip()
    print(f"    账号: {login}")
    print(f"    权限: {scopes or '(fine-grained token，无 scope 头)'}")

    # 2. 仓库
    full = args.repo or f"{login}/{args.name}"
    step(2, TOTAL, f"准备仓库 {full}")
    owner, repo = full.split("/", 1)
    st, _, info = api(f"/repos/{full}")
    if st == 200:
        print(f"    仓库已存在")
    else:
        print(f"    创建新仓库 {repo} (private={args.private})")
        st, _, info = api("/user/repos", "POST", {
            "name": repo, "private": bool(args.private),
            "description": "Hunk Haven iOS wrapper (WKWebView + local HTTP server)",
            "auto_init": False,
        })
        if st not in (200, 201):
            die(f"建仓库失败（HTTP {st}）: {info.get('message', info)}")
        print(f"    已创建: {info.get('html_url')}")

    # 3. 推送
    step(3, TOTAL, "推送代码")
    remote_url = f"https://x-access-token:{TOKEN}@github.com/{full}.git"
    def git(*a, check=True):
        p = subprocess.run(["git"] + list(a), cwd=ROOT, capture_output=True, text=True,
                           encoding="utf-8", errors="replace")
        if check and p.returncode != 0:
            die(f"git {' '.join(a[:2])} 失败:\n{p.stderr[-1500:]}")
        return p

    git("remote", "remove", "origin", check=False)
    git("remote", "add", "origin", remote_url)
    git("branch", "-M", "main", check=False)
    p = git("push", "-u", "origin", "main", "--force", check=False)
    if p.returncode != 0:
        die(f"推送失败:\n{p.stderr[-1500:]}")
    print("    推送完成")

    # 4. 找 workflow
    step(4, TOTAL, "定位 workflow")
    wf_id = None
    for attempt in range(6):
        st, _, wfs = api(f"/repos/{full}/actions/workflows")
        if st == 200 and wfs.get("workflows"):
            for w in wfs["workflows"]:
                if "Build iOS IPA" in (w.get("name") or ""):
                    wf_id = w["id"]; break
            if wf_id: break
        time.sleep(5)
    if not wf_id:
        die("没找到 workflow。确认 .github/workflows/build-ipa.yml 已推送上去")
    print(f"    workflow id = {wf_id}")

    # 5. 触发
    step(5, TOTAL, "触发云端编译")
    before = set()
    st, _, runs = api(f"/repos/{full}/actions/runs?per_page=10")
    if st == 200:
        before = {r["id"] for r in runs.get("workflow_runs", [])}
    st, _, _ = api(f"/repos/{full}/actions/workflows/{wf_id}/dispatches", "POST",
                   {"ref": "main", "inputs": {"bundle_id": "com.O8Je.V2habW"}})
    if st not in (204, 201, 200):
        die(f"触发失败（HTTP {st}）。常见原因：token 缺 workflow 权限")
    print("    已触发")

    # 6. 等完成
    step(6, TOTAL, "等待 macOS 编译（约 12–18 分钟）")
    run_id = None
    t0 = time.time()
    while time.time() - t0 < args.timeout:
        st, _, runs = api(f"/repos/{full}/actions/runs?per_page=10")
        if st == 200:
            for r in runs.get("workflow_runs", []):
                if r["id"] in before:
                    continue
                run_id = r["id"]
                status, concl = r["status"], r.get("conclusion")
                el = int(time.time() - t0)
                print(f"\r    {status:<12} {concl or '':<10}  {el//60}m{el%60:02d}s", end="", flush=True)
                if status == "completed":
                    print()
                    if concl != "success":
                        die(f"编译失败（{concl}）。日志: {r['html_url']}")
                    break
        time.sleep(15)
        if run_id:
            st2, _, rr = api(f"/repos/{full}/actions/runs/{run_id}")
            if st2 == 200 and rr.get("status") == "completed":
                if rr.get("conclusion") != "success":
                    die(f"编译失败（{rr.get('conclusion')}）。日志: {rr['html_url']}")
                break
    else:
        die(f"等待超时（{args.timeout}s）")

    # 7. 下载 artifact
    step(7, TOTAL, "下载 IPA")
    st, _, arts = api(f"/repos/{full}/actions/runs/{run_id}/artifacts")
    if st != 200 or not arts.get("artifacts"):
        die("没有 artifact，可能编译没产出 IPA")
    art = None
    for a in arts["artifacts"]:
        if "unsigned" in a["name"].lower() or a["name"].startswith("HunkHaven"):
            art = a; break
    art = art or arts["artifacts"][0]
    print(f"    {art['name']}  {art['size_in_bytes']/1024/1024:.1f} MB")

    os.makedirs(OUT, exist_ok=True)
    zip_path = os.path.join(OUT, "artifact.zip")
    # 先拿重定向地址，再不带 token 下载（GitHub 的 blob 地址自带签名）
    st, hdr, _ = api(f"/repos/{full}/actions/artifacts/{art['id']}/zip", raw=True, follow=False)
    if st in (301, 302, 303, 307, 308):
        url = hdr.get("Location")
        req = urllib.request.Request(url)
        with urllib.request.urlopen(req, timeout=600) as r, open(zip_path, "wb") as f:
            shutil.copyfileobj(r, f)
    else:
        # 直接下（小文件可能不重定向）
        req = urllib.request.Request(f"https://api.github.com/repos/{full}/actions/artifacts/{art['id']}/zip")
        req.add_header("Authorization", "Bearer " + TOKEN)
        req.add_header("User-Agent", "hunkhaven-build")
        with urllib.request.urlopen(req, timeout=600) as r, open(zip_path, "wb") as f:
            shutil.copyfileobj(r, f)
    print(f"    下载 {os.path.getsize(zip_path)/1024/1024:.1f} MB")

    ipa_path = None
    with zipfile.ZipFile(zip_path) as z:
        for n in z.namelist():
            if n.lower().endswith(".ipa"):
                z.extract(n, OUT)
                ipa_path = os.path.join(OUT, n)
                break
    if not ipa_path:
        die("artifact 里没有 .ipa")
    final = os.path.join(OUT, "HunkHaven-unsigned.ipa")
    if os.path.abspath(ipa_path) != os.path.abspath(final):
        shutil.move(ipa_path, final)
    print(f"    IPA: {final}  ({os.path.getsize(final)/1024/1024:.1f} MB)")

    if args.no_resign:
        print(f"\n完成（未签名）: {final}")
        return

    # 8. 重签
    step(8, TOTAL, "用你的证书重签")
    cert = os.path.join(ROOT, "certs", "cert.p12")
    prov = os.path.join(ROOT, "certs", "cert.mobileprovision")
    if not (os.path.exists(cert) and os.path.exists(prov)):
        die("certs/ 下没有 cert.p12 / cert.mobileprovision")
    zsign = None
    for c in (os.path.join(ROOT, "scripts", "zsign.exe"), shutil.which("zsign")):
        if c and os.path.exists(c):
            zsign = c; break
    if not zsign:
        print("\n    没有 zsign.exe，先下载：")
        print("      https://github.com/zhlynn/zsign/releases  → 放到 ios/scripts/zsign.exe")
        print(f"    未签名 IPA 在: {final}")
        return
    signed = os.path.join(OUT, "HunkHaven-signed.ipa")
    p = subprocess.run([zsign, "-k", cert, "-p", "1", "-m", prov,
                        "-b", "com.O8Je.V2habW", "-z", "9", "-o", signed, final],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    print(p.stdout[-1500:] if p.stdout else "")
    if p.returncode != 0 or not os.path.exists(signed):
        die(f"zsign 失败:\n{p.stderr[-1500:]}")
    print(f"\n完成: {signed}  ({os.path.getsize(signed)/1024/1024:.1f} MB)")
    print("用 Sideloadly / 爱思助手 / iloader 装到你那台 iPhone 即可")

if __name__ == "__main__":
    main()
