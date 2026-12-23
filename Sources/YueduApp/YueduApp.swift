import SwiftUI

@main
struct YueduApp: App {
    var body: some Scene {
        WindowGroup {
            BanyeRootView()
                .environmentObject(BookSourceRepository.shared)
                .environmentObject(BookshelfRepository.shared)
                .environmentObject(DownloadManager.shared)
                .tint(DS.accent)
        }
    }
}
