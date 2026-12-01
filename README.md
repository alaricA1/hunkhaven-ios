# Hunk Haven → iOS IPA

把 hunkhaven.com 的网页游戏装进 WKWebView，做成可自签安装的 IPA。

---

## 为什么不是简单的 WebView 套壳

游戏资源里有**站点根绝对路径**，最常见的是字体：

```css
/* shell.css */
@font-face { src: url("../h/a680ddf82cb264ba.woff2") format("woff2"); }
```

从 `/world-1113/shell.css` 出发，`../h/` 解析到**站点根 `/h/`**。如果直接用 `file://` 加载，这个路径会指到手机文件系统的根目录，字体、部分贴图、区域跳转全部 404。

所以本工程内嵌了一个**本地 HTTP 服务器**，WKWebView 加载 `http://127.0.0.1:<port>/world-1113/`：

| 好处 | 说明 |
|---|---|
| 绝对路径全对 | `/h/`、`/shared/`、区域子应用 `../<region>-hd2d-1113/` 都按站点根解析 |
| 安全上下文 | `127.0.0.1` 属 secure context，localStorage / WebGL / ES Module 正常 |
| Service Worker 可用 | 只是我们不用它（见下） |
| 零改动 | 游戏一行代码都不用改 |

顺带一个佐证：原站的 CSP 里本来就留了本地地址，说明开发者也用同样方式调试：

```
connect-src 'self' blob: https: http://127.0.0.1:* http://localhost:* ws://127.0.0.1:* ws://localhost:*
```

## 目录结构

```
ios/
├── project.yml                       XcodeGen 工程描述（也可手动建工程）
├── HunkHaven/
│   ├── AppDelegate.swift             音频会话配置
│   ├── SceneDelegate.swift           窗口
│   ├── ViewController.swift          WKWebView + 启动本地服务
│   ├── MiniServer.swift              零依赖的静态文件 HTTP 服务器
│   ├── Info.plist                    含 NSAllowsLocalNetworking
│   └── www/                          ← 由 sync_www.py 生成（约 298 MB）
├── scripts/
│   ├── sync_www.py                   Windows：把抓到的站点镜像同步成 www
│   ├── build-ipa.sh                  macOS：编译 + 打 IPA
│   └── resign-windows.ps1            Windows：用你的证书重签
└── .github/workflows/build-ipa.yml   没有 Mac 时用 GitHub 免费 macOS 编译
```

---

## 三条路，按你手上的设备选

### 路线 A：有 Mac

```bash
# 1) 在 Windows 上准备资源
python ios/scripts/sync_www.py

# 2) 把整个 ios/ 拷到 Mac，然后
brew install xcodegen
cd ios && chmod +x scripts/build-ipa.sh
./scripts/build-ipa.sh
# 产出 ios/build/HunkHaven.ipa（未签名）
```

如果要直接在 Mac 上签好：

```bash
./scripts/build-ipa.sh "iPhone Distribution: 你的名字 (XXXXXX)" "你的TeamID"
```

### 路线 B：没有 Mac（推荐）

用 GitHub 免费提供的 macOS 机器编译：

1. 把 `ios/` 目录推到一个 GitHub 仓库（**注意 `www/` 有 298 MB，需要开 Git LFS，或者先不提交 www，改用 Actions 里从 Release 下载**）
2. 仓库 → Actions → **Build iOS IPA** → Run workflow
3. 跑完（约 10–15 分钟）下载 Artifacts：`HunkHaven-unsigned.ipa`
4. 回到 Windows，用 `resign-windows.ps1` 自签

> www 太大进 Git 不方便时：把 `www` 打成 zip 传到仓库的 Release，workflow 里加一步下载解压即可。也可以把 www 拆成两个 zip（代码包 / 资源包）。

### 路线 C：用现成的 WebView 壳（最快，但要有一个壳 IPA）

任何一个 WKWebView 容器 App 的 IPA 都能当壳：

1. 解包 IPA，进入 `Payload/xxx.app/`
2. 把我们的 `www/` 整个放进去
3. 改它的 `ViewController` 指向 `www/world-1113/index.html` —— **但这条路会遇到本文开头说的绝对路径问题**，除非那个壳也内置了本地服务器
4. 用你的证书重签

所以路线 C 只有在这个壳本身用 `GCDWebServer` / `Swifter` 之类加载本地目录时才省事。否则还是走 A / B。

---

## 自签（Windows）

```powershell
cd ios\scripts

# 前提：zsign.exe 放在同目录
# 下载 https://github.com/zhlynn/zsign/releases 选 Windows 版

.\resign-windows.ps1 `
  -Ipa ..\build\HunkHaven.ipa `
  -P12 "你的证书.p12" `
  -P12Pass "证书密码" `
  -MobileProvision "你的描述文件.mobileprovision"
```

脚本会做这些：

| 步骤 | 内容 |
|---|---|
| 1 | 校验三个输入文件存在 |
| 2 | 找 zsign（找不到会提示下载地址和图形替代方案） |
| 3 | 从 `.mobileprovision` 里抠出 plist，读 `application-identifier` 和过期时间，**自动推断 bundle id** |
| 4 | 校验 IPA 结构：`Payload/*.app/Info.plist`、可执行文件、`www/` 是否嵌入 |
| 5 | `zsign -k p12 -p pass -m prov -b bundleid -z 9` |
| 6 | 复检签名产物：`embedded.mobileprovision`、`_CodeSignature/CodeResources`、`www/` |

装的时候用 **Sideloadly**（最省事）、**爱思助手**（工具箱 → IPA 签名）或 **AltStore**。

不想用脚本就直接用 Sideloadly：把 ipa 拖进去，登录 Apple ID，它自动签。

---

## iOS 上已知的行为差异

| 项 | 表现 | 处理 |
|---|---|---|
| **Service Worker** | WKWebView 对 `http://127.0.0.1` 支持 SW，但首次加载会尝试注册 `/sw.js` | 游戏代码有 try/catch，失败不影响；`sync_www.py` 已跳过 `/h/` 下 533 个 SW 缓存别名，省 17 MB |
| **`/api/e` 遥测** | 打不到服务器，静默失败 | 有 catch，不影响 |
| **AI 对话 / 在线 TTS** | 本来就被官方关掉了（`aiApiOn()` 恒 false） | 无需处理。语音走 `voice-pack/` 预生成音频，本地可播 |
| **iframe 嵌套区域** | 同源 `127.0.0.1`，正常 | — |
| **WebGL（three.js）** | iOS 14+ WKWebView 支持，但 `high` 画质吃显存 | 游戏默认 `lite` 画质，设置里可切 |
| **横竖屏** | 游戏有竖屏提示页（`#rotate`） | Info.plist 已允许竖屏，会正常显示提示 |
| **存档** | localStorage 在 App 沙盒里持久化 | 重签覆盖安装一般保留；重大版本升级前先在游戏设置里导出 |

## 体积

| | |
|---|---|
| www 资源 | 297.5 MB（4602 个文件） |
| IPA 预估 | 约 250–290 MB（zip 压缩后） |
| App Store 上限 | 4 GB，自签无此限制 |

体积主要来自 PNG 50 MB + WebP 85 MB + 字体 41 MB + 语言包 22 MB。

**能砍的地方**：

- 删 `game/i18n/{en,ja,ko}.json` → 省 16.8 MB（只留简中/繁中）
- 删 `cast-walk-web-1121/half/*` → 省若干（half 是手机档图集，手机反而需要，别删这个，改删 `full/`）
- 删 `world-1113/game/portraits/*/swim/` → 泳装立绘，没解锁就用不到

---

## 打包后会验证什么

`build-ipa.sh` / workflow 里都会检查这三件事，任一失败就退出：

1. `HunkHaven.app/www/world-1113/index.html` 存在（资源真的进了 bundle）
2. `HunkHaven.app/www/homestead-hd2d-1113/index.html` 存在（不再依赖网络）
3. `.app` 里有可执行文件 Mach-O

装到手机后如果卡在「正在解包并启动本地服务…」，看 `fail()` 给的提示：

- `找不到 www 资源目录` → 打包时 `www` 没进 resources，检查 `project.yml` 的 `type: folder` 和 `buildPhase: resources`
- `本地 HTTP 服务启动失败` → 端口被别的进程占了，改 `MiniServer.start(root:preferredPort:)` 的端口
- `www 里没有 world-1113/index.html` → 同步脚本没跑或跑失败
