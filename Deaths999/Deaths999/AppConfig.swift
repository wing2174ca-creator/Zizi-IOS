import Foundation

/// 《999種死法》iOS 外殼設定（TestFlight 測試版）。
/// 測試版原則：正式版模式維持關閉——不啟用付費牆、不顯示廣告、
/// 測試解鎖開關保留，與公開試玩連結行為一致。外殼不注入任何
/// 收費或廣告代碼；遊戲本體以 deaths999-webapp/index.html 原樣入包。
enum AppConfig {
    /// 自訂 URL scheme：WKWebView 以 deaths999://app/... 載入包內
    /// deaths999-webapp/，離線可用、無網絡依賴，localStorage 進度
    /// 以持久化資料儲存留在 App 資料目錄。
    static let webScheme = "deaths999"
    static let webHost = "app"
    static var startURL: URL { URL(string: "\(webScheme)://\(webHost)/index.html")! }
}
