import SwiftUI
import UIKit

/// 方向遮罩（第二層）：Info.plist 的方向宣告是上限，但 SwiftUI 應用程式
/// 在 iPhone 上要可靠地強制橫向，還需要應用程式委派回傳方向遮罩。
/// 建置 1–3 只有 plist 宣告、沒有委派，真機結果是無法打橫；此處補上：
/// iPhone 只回傳橫向（左右），iPad 維持四方向不變。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return .all
        }
        return .landscape
    }
}

@main
struct Deaths999App: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
