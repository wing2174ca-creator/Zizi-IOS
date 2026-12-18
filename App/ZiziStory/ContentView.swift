import SwiftUI

struct ContentView: View {
    @ObservedObject var store: StoreKitManager
    var body: some View {
        WebView(store: store)
            .ignoresSafeArea()
    }
}
