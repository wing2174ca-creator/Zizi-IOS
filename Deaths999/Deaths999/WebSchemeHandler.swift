import Foundation
import WebKit

/// 把應用程式包內的 deaths999-webapp/ 資料夾以 deaths999://app/<檔名> 提供給 WKWebView。
/// 好處：網頁程式的相對路徑 fetch('chars-img-1.json') 等 28 個載入器
/// 完全不用改寫；不需在本機開 HTTP 服務（無埠號、無 ATS 例外、離線可用）。
/// 另支援 HTTP Range 請求（206 Partial Content），讓錄音（.m4a）與
/// 影片（.mp4）在 WKWebView 內可正常播放與拖動進度。
final class WebSchemeHandler: NSObject, WKURLSchemeHandler {
    private let folder: URL
    init(webappFolder: URL) { self.folder = webappFolder }

    static var webappFolderURL: URL? {
        Bundle.main.url(forResource: "deaths999-webapp", withExtension: nil)
    }

    private static let mime: [String: String] = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8", "txt": "text/plain; charset=utf-8",
        "png": "image/png", "jpg": "image/jpeg", "webp": "image/webp",
        "css": "text/css; charset=utf-8", "svg": "image/svg+xml"
    ]

    /// Range 解析結果：整檔、部分（start...end 含兩端）、無法滿足。
    private enum RangeOutcome {
        case full
        case partial(start: Int, end: Int)
        case unsatisfiable
    }

    /// 解析單一 Range 標頭（bytes=start-end、bytes=start-、bytes=-suffix）。
    /// 格式不合法或多段範圍（逗號）一律回 .full（忽略標頭、整檔回應）；
    /// end 超出檔尾時夾取至檔尾；start 已超出檔尾時回 .unsatisfiable（416）。
    private static func parseRange(header: String?, total: Int) -> RangeOutcome {
        guard let raw = header?.trimmingCharacters(in: .whitespaces),
              raw.hasPrefix("bytes=") else { return .full }
        let spec = raw.dropFirst("bytes=".count)
        guard !spec.contains(",") else { return .full }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .full }
        if parts[0].isEmpty {
            // bytes=-suffix：取最後 suffix 個位元組
            guard let suffix = Int(parts[1]), suffix > 0 else { return .full }
            if total == 0 { return .unsatisfiable }
            return .partial(start: max(0, total - suffix), end: total - 1)
        }
        guard let start = Int(parts[0]) else { return .full }
        if start >= total { return .unsatisfiable }
        if parts[1].isEmpty { return .partial(start: start, end: total - 1) }
        guard let last = Int(parts[1]) else { return .full }
        let end = min(last, total - 1)
        guard end >= start else { return .full }
        return .partial(start: start, end: end)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { urlSchemeTask.didFailWithError(URLError(.badURL)); return }
        var path = url.path
        if path == "/" || path.isEmpty { path = "/index.html" }
        let file = folder.appendingPathComponent(String(path.dropFirst()))
        guard file.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path),
              let data = try? Data(contentsOf: file) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let ext = file.pathExtension.lowercased()
        var headers = ["Content-Type": Self.mime[ext] ?? "application/octet-stream",
                       "Access-Control-Allow-Origin": "*",
                       "Accept-Ranges": "bytes"]
        let rangeHeader = urlSchemeTask.request.value(forHTTPHeaderField: "Range")
        switch Self.parseRange(header: rangeHeader, total: data.count) {
        case .full:
            headers["Content-Length"] = "\(data.count)"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
        case .partial(let start, let end):
            let slice = data.subdata(in: start..<(end + 1))
            headers["Content-Length"] = "\(slice.count)"
            headers["Content-Range"] = "bytes \(start)-\(end)/\(data.count)"
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(slice)
        case .unsatisfiable:
            headers["Content-Length"] = "0"
            headers["Content-Range"] = "bytes */\(data.count)"
            let response = HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: headers)!
            urlSchemeTask.didReceive(response)
        }
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
