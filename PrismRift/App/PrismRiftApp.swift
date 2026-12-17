import SwiftUI
import UIKit

@main
struct PrismRiftApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The camera picture and the hit maths assume landscape with the home indicator on the right.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .landscapeRight
    }
}
