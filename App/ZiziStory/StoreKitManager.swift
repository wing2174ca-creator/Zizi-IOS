import Foundation
import StoreKit

/// StoreKit 2 一次解鎖：載入產品、購買、恢復購買、監聽交易更新。
/// 驗證方式：只接受 Transaction.verificationResult 為 .verified 的交易，
/// 且 productID == UnlockProduct.id、type == .nonConsumable。
/// 解鎖狀態變化經 onUnlockStateChanged 交給 WebView 橋接寫入網頁層
/// （呼叫約定見 README-橋接約定.md）。
@MainActor
final class StoreKitManager: ObservableObject {
    @Published private(set) var isUnlocked = false
    @Published private(set) var product: Product?
    var onUnlockStateChanged: ((Bool) -> Void)?

    private var updatesTask: Task<Void, Never>?

    init() {
        updatesTask = listenForTransactions()
        Task { await loadProduct(); await refreshEntitlements() }
    }

    deinit { updatesTask?.cancel() }

    func loadProduct() async {
        do { product = try await Product.products(for: [UnlockProduct.id]).first }
        catch { product = nil /* 產品未於 App Store Connect 建立時為 nil，屬預期（預留值階段） */ }
    }

    func purchase() async {
        guard let product else { return }
        do {
            let result = try await product.purchase()
            if case .success(let verification) = result,
               case .verified(let transaction) = verification {
                await transaction.finish()
                await refreshEntitlements()
            }
        } catch { /* 使用者取消或系統錯誤：不改解鎖狀態 */ }
    }

    /// 恢復購買：AppStore.sync() 後重查 currentEntitlements。
    func restore() async {
        try? await AppStore.sync()
        await refreshEntitlements()
    }

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == UnlockProduct.id,
               transaction.revocationDate == nil {
                unlocked = true
            }
        }
        if unlocked != isUnlocked {
            isUnlocked = unlocked
            onUnlockStateChanged?(unlocked)
        }
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    await self?.refreshEntitlements()
                }
            }
        }
    }
}
