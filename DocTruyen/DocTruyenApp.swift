import SwiftUI
import UIKit

@main
struct DocTruyenApp: App {
    @StateObject private var disguiseManager = DialerDisguiseManager.shared

    var body: some Scene {
        WindowGroup {
            RootHubContainerView()
                .onAppear {
                    disguiseManager.activateOnLaunchIfNeeded()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                    disguiseManager.activateDisguise()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    disguiseManager.activateDisguise()
                }
        }
    }
}
