import Foundation
import WebKit

/// 把應用程式包內的 webapp/ 資料夾以 ziziapp://app/<檔名> 提供給 WKWebView。
/// 好處：網頁程式的相對路徑 fetch('chars-img-1.json') 等 28 個載入器
/// 完全不用改寫；不需在本機開 HTTP 服務（無埠號、無 ATS 例外、離線可用）。
final class WebSchemeHandler: NSObject, WKURLSchemeHandler {
    private let folder: URL
    init(webappFolder: URL) { self.folder = webappFolder }

    static var webappFolderURL: URL? {
        Bundle.main.url(forResource: "webapp", withExtension: nil)
    }

    private static let mime: [String: String] = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "json": "application/json; charset=utf-8", "txt": "text/plain; charset=utf-8",
        "png": "image/png", "jpg": "image/jpeg", "webp": "image/webp",
        "css": "text/css; charset=utf-8", "svg": "image/svg+xml"
    ]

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
        let headers = ["Content-Type": Self.mime[ext] ?? "application/octet-stream",
                       "Access-Control-Allow-Origin": "*",
                       "Content-Length": "\(data.count)"]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
