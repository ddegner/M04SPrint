import SwiftUI

struct LaunchSettingsSection: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings = LaunchSettings()
    @State private var confirmRemoval = false

    var body: some View {
        Section("Automatic launch") {
            Toggle("Launch at login", isOn: $settings.launchAtLogin)
            if let message = settings.loginMessage {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Toggle(isOn: $settings.launchWhenPrinting) {
                Text("Launch when printing")
                Text("A helper opens M04S Print in the background and quits it when printing finishes. If you open the app yourself, it stays open.")
            }
            .accessibilityLabel("Launch when printing")
            .accessibilityHint("Installs or stops the background helper for the M04S queue.")
            .disabled(settings.busy || settings.helperState == nil)
            if let state = settings.helperState, state != .absent {
                HStack {
                    Text(state == .enabled ? "Print helper enabled" : "Print helper inactive")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove Helper…") { confirmRemoval = true }
                        .disabled(settings.busy)
                }
                .alert("Remove the print helper?", isPresented: $confirmRemoval) {
                    Button("Remove Helper", role: .destructive, action: settings.removeHelper)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This stops the helper and removes its files from your account. Your printer, jobs, and login setting stay the same. Turn on Launch when printing to reinstall it.")
                }
            }
            if settings.helperState == .needsAttention {
                Text("The helper is only partly installed. Turn on Launch when printing to repair it, or remove it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let message = settings.helperError {
                Text(message).font(.callout).foregroundStyle(.secondary)
                Button("Check Again", action: settings.refresh).disabled(settings.busy)
            }
        }
        .onAppear(perform: settings.refresh)
        .onChange(of: scenePhase) {
            if scenePhase == .active { settings.refresh() }
        }
    }
}
