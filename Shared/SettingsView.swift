import M04SCore
import SwiftUI

@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var configuration: PrinterConfiguration

    var settings: PrintSettings {
        get { configuration.settings }
        set {
            var updated = configuration
            updated.settings = newValue
            _ = save(updated)
        }
    }

    @Published var nearby: [NearbyPrinter] = []
    @Published var working = false
    @Published var message = ""
    let engine: PrintEngine
    var onChange: ((PrinterConfiguration) -> Void)?
    private let store: ConfigurationStore?

    init(store: ConfigurationStore?, engine: PrintEngine) {
        self.store = store
        self.engine = engine
        configuration = store?.load() ?? PrinterConfiguration()
        if store == nil { message = PrintFailure.sharedSettingsUnavailable.localizedDescription }
    }

    func reload() {
        guard let saved = store?.load(), saved != configuration else { return }
        configuration = saved
        nearby = []
        message = ""
    }

    private func save(_ updated: PrinterConfiguration) -> Bool {
        guard let store else { return false }
        guard updated != configuration else { return true }
        do {
            try store.save(updated)
            configuration = updated
            onChange?(updated)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func scan() {
        guard !working, store != nil else { return }
        working = true
        message = "Looking for nearby M04S printers…"
        Task {
            defer { working = false }
            do {
                nearby = try await engine.scan()
                message = nearby.isEmpty ? "Turn on your M04S and keep it nearby." : "Select your printer."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func select(_ printer: PrinterSelection) {
        var updated = configuration
        updated.printer = printer
        guard save(updated) else { return }
        nearby = []
        message = ""
    }

    func refreshStatus() {
        guard !working, let printer = configuration.printer else { return }
        working = true
        message = "Checking \(printer.name)…"
        Task {
            defer { working = false }
            do {
                let status = try await engine.status(of: printer)
                if !status.coverClosed {
                    message = "Printer cover is open."
                } else if status.paperPresent != true {
                    message = "The printer detects no paper."
                } else if let battery = status.battery {
                    message = "Paper detected. Battery \(battery)%."
                } else {
                    message = "Paper detected and cover closed."
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct SettingsView<Additional: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var additional: () -> Additional

    var body: some View {
        Form {
            Section("Printer") {
                PrinterControls(model: model)
            }

            Section("Paper and print defaults") {
                Picker("Loaded roll", selection: $model.settings.roll) {
                    ForEach(RollWidth.allCases) { Text($0.label).tag($0) }
                }
                ThermalControls(settings: $model.settings)
            }
            additional()
        }
        .formStyle(.grouped)
    }
}

struct PrinterControls: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        LabeledContent("Selected printer", value: model.configuration.printer?.name ?? "None selected")
        HStack {
            Button("Find Printer", action: model.scan)
            if model.configuration.printer != nil {
                Button("Check Status", action: model.refreshStatus)
            }
            if model.working { ProgressView().controlSize(.small) }
        }
        .buttonStyle(.borderless)
        .disabled(model.working)
        ForEach(model.nearby) { printer in
            Button {
                model.select(printer.selection)
            } label: {
                LabeledContent(printer.selection.name, value: "\(printer.signal) dBm")
            }
            .disabled(model.working)
        }
        if !model.message.isEmpty {
            Text(model.message)
                .font(.callout).foregroundStyle(.secondary)
                .accessibilityIdentifier("printerStatus")
        }
    }
}

struct ThermalControls: View {
    @Binding var settings: PrintSettings

    var body: some View {
        Picker("Rendering", selection: $settings.rendering) {
            ForEach(RenderingMode.allCases) { Text($0.rawValue).tag($0) }
        }
        if settings.rendering == .photo {
            Picker("Dithering", selection: $settings.photoDither) {
                ForEach(PhotoDither.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Photo tone", selection: Binding(
                get: { settings.effectivePhotoTone },
                set: { settings.photoTone = $0 }
            )) {
                ForEach(settings.availablePhotoTones) { Text($0.rawValue).tag($0) }
            }
            Toggle("Auto contrast", isOn: $settings.autoContrast)
            Toggle("Increase local contrast", isOn: $settings.localContrast)
        }
        Picker("Darkness", selection: $settings.darkness) {
            ForEach(Darkness.allCases) { Text($0.rawValue).tag($0) }
        }
        Toggle("Trim trailing blank paper", isOn: $settings.trimTrailingBlank)
        Picker("Tear-off feed", selection: $settings.feed) {
            ForEach(TearOffFeed.allCases) { Text($0.rawValue).tag($0) }
        }
    }
}
