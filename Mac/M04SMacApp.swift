import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct M04SMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("M04S Print", id: "printerSettings") {
            MacSettings(service: delegate.service)
                .frame(minWidth: 480, idealWidth: 550, minHeight: 530)
        }
        WindowGroup("Print Photo", id: "printPhoto", for: URL.self) { $url in
            if let url {
                MacPhotoPrintView(url: url, printerSetup: delegate.service.settings)
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 820, height: 590)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Print Photo…", action: choosePhoto).keyboardShortcut("p")
            }
        }
        MenuBarExtra("M04S Print", systemImage: "printer") {
            Button("Print Photo…", action: choosePhoto)
            Button("Printer Settings…") {
                openWindow(id: "printerSettings")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Button("Quit M04S Print") { NSApp.terminate(nil) }
        }
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Photo"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openWindow(id: "printPhoto", value: url)
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    let service = MacPrintService()
    func applicationDidFinishLaunching(_ notification: Notification) { service.start() }
}

private struct MacSettings: View {
    @ObservedObject var service: MacPrintService

    var body: some View {
        SettingsView(model: service.settings) {
            Section("Mac print queue") {
                Text(service.message)
                    .font(.callout)
                if let paperDefaultError = service.paperDefaultError {
                    Text(paperDefaultError).font(.callout).foregroundStyle(.secondary)
                }
                Button("Copy IPP Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(MacPrintService.address, forType: .string)
                }
                Text("In Printers & Scanners, add an IP printer at 127.0.0.1:8631. Choose Internet Printing Protocol (IPP) and enter ipp/print for Queue.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            LaunchSettingsSection()
        }
    }
}
