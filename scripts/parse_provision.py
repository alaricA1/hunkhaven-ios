#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""解析 .mobileprovision：抠出 plist，读 team / bundle id / 过期时间 / 设备列表。"""
import sys, io, plistlib, os, datetime
sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="replace")

path = sys.argv[1] if len(sys.argv) > 1 else r"D:\HunkHaven\ios\certs\cert.mobileprovision"
data = open(path, "rb").read()
print(f"文件: {os.path.basename(path)}  {len(data)} B")

i = data.find(b"<?xml")
j = data.find(b"</plist>")
if i < 0 or j < 0:
    print("!! 不是标准 CMS+plist 结构")
    sys.exit(1)
plist_bytes = data[i:j + len(b"</plist>")]
p = plistlib.loads(plist_bytes)

def g(k, d=None):
    return p.get(k, d)

print("\n===== 基本信息 =====")
print(f"名称            : {g('Name')}")
print(f"Team 名称       : {g('TeamName')}")
print(f"Team ID         : {', '.join(g('TeamIdentifier', []))}")
print(f"类型            : {'开发(Development)' if g('ProvisionedDevices') else '分发(AdHoc/AppStore)'}")
print(f"创建时间        : {g('CreationDate')}")
exp = g('ExpirationDate')
print(f"过期时间        : {exp}")
if exp:
    now = datetime.datetime.now(exp.tzinfo) if exp.tzinfo else datetime.datetime.now()
    left = (exp - now).days
    print(f"剩余            : {left} 天" + ("  <<< 已过期！" if left < 0 else ""))

print("\n===== 权限 (Entitlements) =====")
ent = g('Entitlements', {})
for k, v in ent.items():
    if isinstance(v, list):
        print(f"  {k}: {v}")
    else:
        print(f"  {k}: {v}")

print("\n===== 允许的设备 =====")
devs = g('ProvisionedDevices', [])
if devs:
    print(f"共 {len(devs)} 台（自签只能装这些设备）")
    for d in devs:
        print(f"  {d}")
else:
    print("无（企业证书或 App Store 分发）")

print("\n===== 允许的证书 =====")
certs = g('DeveloperCertificates', [])
print(f"共 {len(certs)} 张")
import hashlib, base64
for c in certs:
    try:
        der = c if isinstance(c, bytes) else bytes(c)
        h = hashlib.sha1(der).hexdigest().upper()
        print(f"  SHA1 指纹: {h}   ({len(der)} B)")
        open(os.path.join(os.path.dirname(path), f"prov_cert_{h[:8]}.cer"), "wb").write(der)
        print(f"    已导出: prov_cert_{h[:8]}.cer")
    except Exception as e:
        print("  解析失败:", e)

print("\n===== 支持的设备能力 =====")
for k in ("ProvisionsAllDevices", "get-task-allow", "beta-reports-active", "aps-environment"):
    if k in p:
        print(f"  {k}: {p[k]}")
if "get-task-allow" in ent:
    print(f"  entitlements.get-task-allow: {ent['get-task-allow']}  （True=可调试签名）")
