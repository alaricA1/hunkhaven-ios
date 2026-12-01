<#
.SYNOPSIS
    在 Windows 上把未签名的 HunkHaven.ipa 用你自己的证书重签成可安装的 IPA。

.DESCRIPTION
    iOS 的二进制必须在 macOS 上编译，但**签名**可以在 Windows 完成。
    流程：未签名 IPA → 改 bundle id → 塞入 provisioning profile → zsign 重签 → 新 IPA
    签好的 IPA 用 Sideloadly / 爱思助手 / AltStore 装进 iPhone。

.EXAMPLE
    .\resign-windows.ps1 -Ipa ..\build\HunkHaven.ipa -P12 cert.p12 -P12Pass 123456 `
        -MobileProvision dev.mobileprovision -BundleId com.yourname.hunkhaven

.EXAMPLE
    # 没有 zsign 时，脚本会告诉你去哪下
    .\resign-windows.ps1 -Ipa HunkHaven.ipa -P12 cert.p12 -P12Pass 123456 -MobileProvision dev.mobileprovision
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Ipa,
    [Parameter(Mandatory = $true)][string]$P12,
    [Parameter(Mandatory = $true)][string]$P12Pass,
    [Parameter(Mandatory = $true)][string]$MobileProvision,
    [string]$BundleId = "",
    [string]$Zsign = "",
    [string]$Out = ""
)

$ErrorActionPreference = 'Stop'
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

# ---------- 1. 检查输入 ----------
Info "检查输入文件"
foreach ($f in @($Ipa, $P12, $MobileProvision)) {
    if (-not (Test-Path $f)) { Die "找不到文件：$f" }
    $size = (Get-Item $f).Length
    Write-Host ("    {0,-40} {1,10:N0} B" -f (Split-Path $f -Leaf), $size)
}

if (-not $Out) {
    $Out = Join-Path (Split-Path $Ipa -Parent) ((Split-Path $Ipa -LeafBase) + "-signed.ipa")
}

# ---------- 2. 找到 zsign ----------
Info "查找 zsign"
$candidates = @()
if ($Zsign) { $candidates += $Zsign }
$candidates += @(
    (Join-Path $PSScriptRoot 'zsign.exe'),
    (Join-Path $PSScriptRoot 'zsign\zsign.exe'),
    'zsign.exe'
)
$zsignPath = $null
foreach ($c in $candidates) {
    if (Test-Path $c) { $zsignPath = (Resolve-Path $c).Path; break }
    $cmd = Get-Command $c -ErrorAction SilentlyContinue
    if ($cmd) { $zsignPath = $cmd.Source; break }
}
if (-not $zsignPath) {
    Warn "没找到 zsign.exe"
    Write-Host @"

  下载（选 Windows 版，解压后把 zsign.exe 放到本脚本同目录）：
    https://github.com/zhlynn/zsign/releases

  也可以用图形工具代替，不用本脚本：
    · Sideloadly   https://sideloadly.io          （最简单，拖入 ipa + 登录 Apple ID）
    · 爱思助手     https://www.i4.cn               （国内常用，工具箱 → IPA 签名）
    · AltStore     https://altstore.io             （需要 AltServer 常驻）

  本脚本的价值在于：证书是 .p12 + .mobileprovision 时能批量/无人值守重签。
"@ -ForegroundColor Gray
    exit 1
}
Ok "zsign: $zsignPath"

# ---------- 3. 读 provisioning profile 里的 bundle id ----------
Info "解析 provisioning profile"
$tmpDir = Join-Path $env:TEMP ("hh_resign_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

# .mobileprovision 是 CMS 包裹的 plist，用 Python 从里面抠 <plist> 段
$provPlist = Join-Path $tmpDir 'prov.plist'
$pyExtract = @'
import sys, re
data = open(sys.argv[1], 'rb').read()
i = data.find(b'<?xml')
j = data.find(b'</plist>')
if i < 0 or j < 0:
    sys.exit("mobileprovision 里没找到 plist 段")
open(sys.argv[2], 'wb').write(data[i:j + len(b'</plist>')])
'@
$pyFile = Join-Path $tmpDir 'extract.py'
Set-Content -Path $pyFile -Value $pyExtract -Encoding UTF8
& python $pyFile $MobileProvision $provPlist
if ($LASTEXITCODE -ne 0) { Die "解析 mobileprovision 失败" }

$provText = Get-Content $provPlist -Raw
$provAppId = $null
if ($provText -match '<key>application-identifier</key>\s*<string>([^<]+)</string>') {
    $provAppId = $Matches[1]
}
$provName = $null
if ($provText -match '<key>Name</key>\s*<string>([^<]+)</string>') {
    $provName = $Matches[1]
}
$expire = $null
if ($provText -match '<key>ExpirationDate</key>\s*<date>([^<]+)</date>') {
    $expire = $Matches[1]
}
Write-Host "    描述文件名称 : $provName"
Write-Host "    application-identifier : $provAppId"
Write-Host "    过期时间     : $expire"

if ($expire) {
    try {
        $expDate = [datetime]::Parse($expire)
        if ($expDate -lt (Get-Date)) { Die "描述文件已过期（$expire），换一个新的" }
        $days = [math]::Round(($expDate - (Get-Date)).TotalDays)
        Warn "描述文件还剩 $days 天"
    } catch {}
}

# 从 application-identifier 推 bundle id（TeamID.com.xxx 去掉 TeamID 前缀）
if (-not $BundleId) {
    if ($provAppId -match '^[A-Z0-9]+\.(.+)$') {
        $BundleId = $Matches[1]
        Info "从描述文件推断 bundle id: $BundleId"
    } else {
        $BundleId = 'com.hunkhaven.app'
        Warn "推断不出 bundle id，用默认值 $BundleId"
    }
}
if ($provAppId -and $provAppId -notmatch '\*' -and $provAppId -ne ($provAppId -replace '^[A-Z0-9]+\.', '')) {
    $wildcardOk = $provAppId.EndsWith('*')
    if (-not $wildcardOk) {
        $expect = ($provAppId -replace '^[A-Z0-9]+\.', '')
        if ($BundleId -ne $expect) {
            Warn "bundle id ($BundleId) 与描述文件 ($expect) 不一致，改用描述文件里的值"
            $BundleId = $expect
        }
    }
}

# ---------- 4. 校验 IPA 结构 ----------
Info "校验 IPA 结构"
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Ipa))
try {
    $entries = $zip.Entries | ForEach-Object { $_.FullName }
    $appEntry = $entries | Where-Object { $_ -match '^Payload/[^/]+\.app/Info\.plist$' } | Select-Object -First 1
    if (-not $appEntry) { Die "IPA 里没找到 Payload/*.app/Info.plist，可能不是合法 IPA" }
    $appDir = ($appEntry -split '/')[1]
    Write-Host "    App 目录: Payload/$appDir"

    $hasWww = $entries | Where-Object { $_ -like "Payload/$appDir/www/world-1113/index.html" }
    if ($hasWww) { Ok "  www 资源已嵌入" } else { Warn "  www 资源没找到，检查打包脚本" }

    $exeName = ($appDir -replace '\.app$', '')
    $hasExe = $entries | Where-Object { $_ -eq "Payload/$appDir/$exeName" }
    if ($hasExe) { Ok "  可执行文件存在: $exeName" } else { Die "缺少可执行文件 Payload/$appDir/$exeName" }

    $count = ($entries | Measure-Object).Count
    Write-Host "    条目总数: $count"
} finally {
    $zip.Dispose()
}

# ---------- 5. 重签 ----------
Info "调用 zsign 重签（bundle id = $BundleId）"
$args = @(
    '-k', (Resolve-Path $P12).Path,
    '-p', $P12Pass,
    '-m', (Resolve-Path $MobileProvision).Path,
    '-b', $BundleId,
    '-o', $Out,
    '-z', '9',                    # 最高压缩
    (Resolve-Path $Ipa).Path
)
Write-Host "    zsign $($args -join ' ')" -ForegroundColor DarkGray
& $zsignPath @args
if ($LASTEXITCODE -ne 0) { Die "zsign 签名失败（常见原因：p12 密码错 / provision 与证书不匹配）" }

if (-not (Test-Path $Out)) { Die "zsign 没产出文件" }
$outSize = (Get-Item $Out).Length
Ok ("签名完成: {0}  ({1:N1} MB)" -f $Out, ($outSize / 1MB))

# ---------- 6. 结果核对 ----------
Info "核对签名后的 IPA"
$zip2 = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $Out))
try {
    $e2 = $zip2.Entries | ForEach-Object { $_.FullName }
    $checks = @{
        'embedded.mobileprovision' = ($e2 | Where-Object { $_ -like "Payload/$appDir/embedded.mobileprovision" })
        '_CodeSignature/CodeResources' = ($e2 | Where-Object { $_ -like "Payload/$appDir/_CodeSignature/CodeResources" })
        'www/world-1113/index.html' = ($e2 | Where-Object { $_ -like "Payload/$appDir/www/world-1113/index.html" })
    }
    foreach ($k in $checks.Keys) {
        if ($checks[$k]) { Ok "  $k" } else { Warn "  缺 $k" }
    }
} finally {
    $zip2.Dispose()
}

Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ""
Ok "全部完成"
Write-Host @"

安装方式（任选其一）：
  · Sideloadly：拖入 $Out，输入 Apple ID
  · 爱思助手：工具箱 → IPA 签名 → 导入 $Out
  · AltStore：把 ipa 放进 AltServer 的目录后从手机安装

注意：7 天免费证书到期要重签一次；开发者账号（$99/年）可到 1 年。
游戏存档在 App 的 localStorage 里，重签覆盖安装一般不会丢，但保险起见先在
游戏内「设置 → 存档」导出一次。

"@ -ForegroundColor Gray
