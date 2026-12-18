import Foundation

/// 《字字有故事》iOS 外殼設定。與 webapp/ios-config.js 的值必須一致。
enum AppConfig {
    /// 自訂 URL scheme：WKWebView 以 ziziapp://app/... 載入包內 webapp/，
    /// 相對 fetch('xxx.json') 因此可原樣運作（見 ios/README.md 取捨說明）。
    static let webScheme = "ziziapp"
    static let webHost = "app"
    static var startURL: URL { URL(string: "\(webScheme)://\(webHost)/index.html")! }

    /// 付費牆總開關（iOS 包預設開啟；網頁版不受此影響）。
    static let paywallEnabled = true
}

enum UnlockProduct {
    /// StoreKit 一次解鎖產品識別碼（2026-12-18 已於 App Store Connect 建立）。
    /// 待 Wing 加入 Apple 付費開發者計劃後，於 App Store Connect 建立
    /// 非消耗型 App 內購買（Non-Consumable）產品，價格 CA$19.99，
    /// 並把此常數與 webapp/ios-config.js 的 productId 同步改為正式值。
    static let id = "ca.zizistory.app.fullunlock"
    static let priceCAD = 19.99
}
