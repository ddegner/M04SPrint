import M04SCore
import SwiftUI

@main
struct M04SPhoneApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = SettingsModel(store: try? .phone(), engine: PrintEngine())

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SettingsView(model: model) {
                    Section("Print from another app") {
                        Text("Open a photo or PDF, tap Share, and choose Print to M04S.")
                    }
                }
                .navigationTitle("M04S Print")
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.reload() }
            }
        }
    }
}
