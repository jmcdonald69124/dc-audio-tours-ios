import SwiftUI

@main
struct DCAudioToursApp: App {
    @UIApplicationDelegateAdaptor(OfflineAppDelegate.self) private var appDelegate
    private let model = AppModel.shared

    init() { Appearance.apply() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { await model.start() }
        }
    }
}
