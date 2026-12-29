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
                .onAppear { delegate.keepOpen() }
        }
        .defaultLaunchBehavior(delegate.launchedByHelper ? .suppressed : .automatic)
        .restorationBehavior(delegate.launchedByHelper ? .disabled : .automatic)
        WindowGroup("Print Photo", id: "printPhoto", for: URL.self) { $url in
            if let url {
                MacPhotoPrintView(url: url, printerSetup: delegate.service.settings)
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(delegate.launchedByHelper ? .disabled : .automatic)
        .defaultSize(width: 820, height: 590)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Print Photo…", action: choosePhoto).keyboardShortcut("p")
            }
        }
        MenuBarExtra("M04S Print", systemImage: "printer") {
            Button("Print Photo…", action: choosePhoto)
            Button("Printer Settings…") {
                delegate.keepOpen()
                openWindow(id: "printerSettings")
                NSApp.activate(ignoringOtherApps: true)
            }
            Divider()
            Button("Quit M04S Print") { NSApp.terminate(nil) }
        }
    }

    private func choosePhoto() {
        delegate.keepOpen()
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
    private var session = PrintLaunchSession(arguments: ProcessInfo.processInfo.arguments, defaults: .standard)
    var launchedByHelper: Bool { session.launchedByHelper }

    func applicationDidFinishLaunching(_ notification: Notification) {
        service.start()
        guard session.isTemporary else { return }
        Task {
            while session.isTemporary {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard session.isTemporary else { return }
                let queueIdle = await service.macQueueIsIdle()
                if session.shouldQuit(macQueueIdle: queueIdle, printerIdle: service.printerIsIdle, now: .now) {
                    NSApp.terminate(nil)
                    return
                }
            }
        }
    }

    func keepOpen() { session.keepOpen() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        keepOpen()
        return true
    }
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
