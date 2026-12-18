import SwiftUI

@main
struct ZiziStoryApp: App {
    @StateObject private var store = StoreKitManager()
    var body: some Scene {
        WindowGroup { ContentView(store: store) }
    }
}
