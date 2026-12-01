import UIKit

/// 极简静态文件 HTTP 服务器（零第三方依赖版）。
/// 若不想引入 Swifter，把 ViewController 里 `EmbeddedServer.shared` 换成 `MiniServer` 即可。
///
/// 为什么必须用本地 HTTP 而不是 file://
///   游戏资源里有 /h/<hash>.woff2 这类**站点根绝对路径**（shell.css 的 @font-face），
///   file:// 下会被解析到文件系统根，直接 404；而 http://127.0.0.1 下就是正确的站点根。
///   同时 127.0.0.1 属于安全上下文，Service Worker / localStorage / WebGL 都能正常工作。
final class MiniServer {

    static let shared = MiniServer()

    private(set) var port: UInt16 = 0
    private var listenFD: Int32 = -1
    private var rootDir: String = ""
    private let queue = DispatchQueue(label: "miniserver.accept", attributes: .concurrent)

    private static let mimeMap: [String: String] = [
        "html": "text/html; charset=utf-8",
        "htm": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "png": "image/png",
        "webp": "image/webp",
        "jpg": "image/jpeg", "jpeg": "image/jpeg",
        "gif": "image/gif",
        "svg": "image/svg+xml",
        "ogg": "audio/ogg",
        "m4a": "audio/mp4",
        "mp3": "audio/mpeg",
        "wav": "audio/wav",
        "woff2": "font/woff2",
        "woff": "font/woff",
        "ttf": "font/ttf",
        "bin": "application/octet-stream",
        "wasm": "application/wasm",
        "txt": "text/plain; charset=utf-8",
        "md": "text/plain; charset=utf-8",
    ]

    /// 启动服务器，返回实际监听端口（0 表示让系统分配）
    @discardableResult
    func start(root: String, preferredPort: UInt16 = 0) -> UInt16? {
        rootDir = root
        for candidate in (preferredPort == 0 ? [UInt16(0)] : [preferredPort, 0]) {
            if let p = bind(port: candidate) {
                port = p
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    self?.acceptLoop()
                }
                return p
            }
        }
        return nil
    }

    private func bind(port: UInt16) -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")   // 只监听回环，不暴露局域网
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 128) == 0 else {
            close(fd)
            return nil
        }
        listenFD = fd

        // 取回系统分配的端口
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        return UInt16(bigEndian: actual.sin_port)
    }

    private func acceptLoop() {
        while listenFD >= 0 {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(listenFD, $0, &len)
                }
            }
            if client < 0 { continue }
            queue.async { [weak self] in
                self?.handle(client: client)
            }
        }
    }

    private func handle(client: Int32) {
        defer { close(client) }
        guard let head = readRequestHead(client) else { return }
        let lines = head.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        var rawPath = String(parts[1])
        if let q = rawPath.firstIndex(of: "?") { rawPath = String(rawPath[..<q]) }

        if method == "OPTIONS" {
            respond(client, status: "204 No Content", headers: [
                "Access-Control-Allow-Origin": "*",
                "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
                "Access-Control-Allow-Headers": "*",
            ], body: Data())
            return
        }
        guard method == "GET" || method == "HEAD" else {
            respondText(client, status: "405 Method Not Allowed", text: "405")
            return
        }

        // 解析请求头（Range 支持，音频/大图拖动需要）
        var rangeHeader: String? = nil
        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                rangeHeader = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            }
        }

        guard let fileURL = resolve(rawPath) else {
            respondText(client, status: "404 Not Found", text: "404 \(rawPath)")
            return
        }
        serveFile(client, url: fileURL, method: method, range: rangeHeader)
    }

    private func readRequestHead(_ fd: Int32) -> String? {
        var buf = [UInt8]()
        var tmp = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let n = recv(fd, &tmp, tmp.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: tmp[0..<n])
            if buf.count >= 4, buf.suffix(4) == [13, 10, 13, 10] { break }
            if buf.count > 65536 { break }
        }
        return String(bytes: buf, encoding: .utf8)
    }

    /// URL 路径 → 磁盘文件（防止路径穿越）
    private func resolve(_ path: String) -> URL? {
        var p = path
        if let decoded = p.removingPercentEncoding { p = decoded }
        while p.hasPrefix("/") { p.removeFirst() }
        let base = URL(fileURLWithPath: rootDir, isDirectory: true)
        var target = base.appendingPathComponent(p)
        // 目录 → index.html
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) {
            if isDir.boolValue {
                target = target.appendingPathComponent("index.html")
            }
        }
        let stdBase = base.standardizedFileURL.path
        let stdTarget = target.standardizedFileURL.path
        guard stdTarget.hasPrefix(stdBase) else { return nil }   // 防 ../ 穿越
        guard FileManager.default.fileExists(atPath: stdTarget) else { return nil }
        return target
    }

    private func serveFile(_ fd: Int32, url: URL, method: String, range: String?) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue else {
            respondText(fd, status: "404 Not Found", text: "404")
            return
        }
        let ext = url.pathExtension.lowercased()
        let mime = Self.mimeMap[ext] ?? "application/octet-stream"

        var start = 0
        var end = size - 1
        var status = "200 OK"
        var extra: [String: String] = [:]
        if let r = range, r.hasPrefix("bytes="), size > 0 {
            let spec = r.dropFirst(6)
            let halves = spec.split(separator: "-", omittingEmptySubsequences: false)
            if halves.count == 2 {
                if let s = Int(halves[0]) { start = s }
                if let e = Int(halves[1]) { end = min(e, size - 1) }
                if halves[0].isEmpty {                      // bytes=-N 末尾 N 字节
                    let n = Int(halves[1]) ?? 0
                    start = max(0, size - n)
                    end = size - 1
                }
                if start <= end, start < size {
                    status = "206 Partial Content"
                    extra["Content-Range"] = "bytes \(start)-\(end)/\(size)"
                } else {
                    start = 0; end = size - 1
                }
            }
        }
        let length = max(0, end - start + 1)

        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(mime)\r\n"
        head += "Content-Length: \(length)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n"
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        _ = head.withCString { send(fd, $0, strlen($0), 0) }

        guard method == "GET", length > 0 else { return }

        // 流式发送，避免把几十 MB 的 webp 整个读进内存
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        if start > 0 { try? fh.seek(toOffset: UInt64(start)) }
        var remaining = length
        let chunk = 256 * 1024
        while remaining > 0 {
            let want = min(chunk, remaining)
            let data = fh.readData(ofLength: want)
            if data.isEmpty { break }
            let sent = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return 0 }
                var off = 0
                while off < data.count {
                    let n = send(fd, base.advanced(by: off), data.count - off, 0)
                    if n <= 0 { return off }
                    off += n
                }
                return off
            }
            if sent <= 0 { break }
            remaining -= sent
        }
    }

    private func respondText(_ fd: Int32, status: String, text: String) {
        respond(fd, status: status, headers: ["Content-Type": "text/plain; charset=utf-8"],
                body: Data(text.utf8))
    }

    private func respond(_ fd: Int32, status: String, headers: [String: String], body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Connection: close\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        _ = head.withCString { send(fd, $0, strlen($0), 0) }
        if !body.isEmpty {
            _ = body.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return 0 }
                return send(fd, base, body.count, 0)
            }
        }
    }
}
