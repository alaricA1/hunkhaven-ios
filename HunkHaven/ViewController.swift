import UIKit
import WebKit

final class ViewController: UIViewController {

    private var webView: WKWebView!
    private var serverPort: UInt16 = 0
    private var started = false
    private let loadOverlay = UIView()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.17, green: 0.11, blue: 0.07, alpha: 1) // #2b1d12 同游戏底色
        setupWebView()
        setupOverlay()
        startServerAndLoad()
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    // MARK: - WebView

    private func setupWebView() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []       // 允许自动播放 BGM
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        cfg.preferences.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.suppressesIncrementalRendering = false

        // 游戏存档在 localStorage，必须持久化
        cfg.websiteDataStore = .default()

        // 允许全屏（游戏里有 requestFullscreen）
        if #available(iOS 15.4, *) {
            cfg.preferences.isElementFullscreenEnabled = true
        }

        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // 关掉长按菜单 / 选中，免得干扰触屏操作
        let css = "body{-webkit-touch-callout:none;-webkit-user-select:none}"
        let js = """
        (function(){
          var s=document.createElement('style');s.innerHTML='\(css)';document.head.appendChild(s);
          document.addEventListener('contextmenu',e=>e.preventDefault(),true);
          document.addEventListener('gesturestart',e=>e.preventDefault(),true);
        })();
        """
        let script = WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        cfg.userContentController.addUserScript(script)

        // 禁用 Service Worker。
        //   理由：sw.js 的 install 阶段会去预缓存一批 /h/<hash>.* 构建产物，
        //   这些是服务端按当前版本算出来的缓存键，本地镜像里不可能全对；
        //   请求失败会让 SW 反复重试并污染 Cache Storage。
        //   游戏自己的代码有降级（prefetch.js 里的 swOk 判断），关掉反而更干净。
        let noSW = """
        (function(){
          try {
            if (window.navigator && navigator.serviceWorker) {
              var noop = function(){ return Promise.reject(new Error('serviceWorker disabled in WKWebView container')); };
              try { Object.defineProperty(navigator.serviceWorker, 'register', { value: noop, writable: false }); } catch(e) { navigator.serviceWorker.register = noop; }
              try { navigator.serviceWorker.getRegistrations = function(){ return Promise.resolve([]); }; } catch(e) {}
              try { navigator.serviceWorker.getRegistration = function(){ return Promise.resolve(undefined); }; } catch(e) {}
              try { Object.defineProperty(navigator.serviceWorker, 'controller', { get: function(){ return null; } }); } catch(e) {}
            }
          } catch(e) {}
          window.__WT_NO_SW__ = true;
        })();
        """
        cfg.userContentController.addUserScript(
            WKUserScript(source: noSW, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
    }

    private func setupOverlay() {
        loadOverlay.backgroundColor = UIColor(red: 0.17, green: 0.11, blue: 0.07, alpha: 1)
        loadOverlay.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = "正在解包并启动本地服务…"
        label.textColor = UIColor(red: 1.0, green: 0.85, blue: 0.60, alpha: 1)
        label.font = .systemFont(ofSize: 15)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        loadOverlay.addSubview(label)
        view.addSubview(loadOverlay)
        NSLayoutConstraint.activate([
            loadOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            loadOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            loadOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loadOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            label.centerXAnchor.constraint(equalTo: loadOverlay.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: loadOverlay.centerYAnchor),
        ])
    }

    // MARK: - 启动本地服务

    private func startServerAndLoad() {
        guard !started else { return }
        started = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            guard let wwwPath = Bundle.main.path(forResource: "www", ofType: nil) else {
                self.fail("找不到 www 资源目录，IPA 打包时资源没有正确嵌入")
                return
            }
            let fm = FileManager.default
            let worldIndex = (wwwPath as NSString).appendingPathComponent("world-1113/index.html")
            guard fm.fileExists(atPath: worldIndex) else {
                self.fail("www 里没有 world-1113/index.html\n路径：\(wwwPath)")
                return
            }

            guard let port = MiniServer.shared.start(root: wwwPath) else {
                self.fail("本地 HTTP 服务启动失败（端口占用或被系统拒绝）")
                return
            }
            self.serverPort = port

            DispatchQueue.main.async {
                self.loadGame(port: port)
            }
        }
    }

    private func loadGame(port: UInt16) {
        // 必须带末尾斜杠：游戏内部用 ../<region>-hd2d-1113/ 相对到这里
        guard let url = URL(string: "http://127.0.0.1:\(port)/world-1113/") else {
            fail("URL 构造失败")
            return
        }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 60
        webView.load(req)
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async {
            self.loadOverlay.isHidden = false
            self.loadOverlay.subviews.compactMap { $0 as? UILabel }.first?.text = message
            self.loadOverlay.subviews.compactMap { $0 as? UILabel }.first?.numberOfLines = 0
        }
    }
}

// MARK: - WKNavigationDelegate

extension ViewController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        UIView.animate(withDuration: 0.3) { self.loadOverlay.alpha = 0 } completion: { _ in
            self.loadOverlay.isHidden = true
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail("加载失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // 首帧还没起来时 127.0.0.1 可能拒绝连接，重试一次
        if (error as NSError).code == NSURLErrorCannotConnectToHost, serverPort > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.loadGame(port: self.serverPort)
            }
            return
        }
        fail("加载失败：\(error.localizedDescription)")
    }

    /// 站内 http://127.0.0.1 放行；外链交给系统
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow); return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        let isLocal = url.host == "127.0.0.1" || url.host == "localhost"
        if isLocal || scheme == "about" || scheme == "blob" || scheme == "data" {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
}

// MARK: - WKUIDelegate

extension ViewController: WKUIDelegate {

    /// 游戏里会用到 alert / confirm
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(ac, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let ac = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        ac.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        present(ac, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let ac = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        ac.addTextField { $0.text = defaultText }
        ac.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
        ac.addAction(UIAlertAction(title: "确定", style: .default) { _ in
            completionHandler(ac.textFields?.first?.text)
        })
        present(ac, animated: true)
    }

    /// target="_blank" 之类的开窗请求
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}
