import M04SCore
import SwiftUI

struct MacPhotoPrintView: View {
    let url: URL
    @ObservedObject var printerSetup: SettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var document: PrintableDocument?
    @State private var orientation = PhotoOrientation.horizontal
    @State private var rollLength = RollLengthChoice.automatic
    @State private var customLengthMM = 100.0
    @State private var preview: Preview?
    @State private var message: String?
    @State private var printTask: Task<Void, Never>?

    private struct Request: Equatable, Sendable {
        let settings: PrintSettings
        let orientation: PhotoOrientation
        let paperLengthMM: Double?
    }

    private struct Preview: Sendable {
        let request: Request
        let raster: RasterPage
        let image: CGImage
    }

    private var request: Request? {
        guard document != nil else { return nil }
        return Request(settings: printerSetup.settings, orientation: orientation,
                       paperLengthMM: rollLength.paperLength(customLength: customLengthMM))
    }

    private var currentPreview: Preview? {
        guard let preview, preview.request == request else { return nil }
        return preview
    }

    var body: some View {
        let request = request
        let previewRequest = printTask == nil ? request : nil
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                previewPane
                Divider()
                Form {
                    Section("Paper") {
                        Picker("Loaded roll", selection: $printerSetup.settings.roll) {
                            ForEach(RollWidth.allCases) { Text($0.label).tag($0) }
                        }
                        Picker("Roll Length", selection: $rollLength) {
                            ForEach(RollLengthChoice.allCases) { Text($0.rawValue).tag($0) }
                        }
                        if rollLength == .custom {
                            TextField("Length (mm)", value: $customLengthMM, format: .number)
                        }
                    }
                    if let request, let document {
                        PhotoOrientationPicker(selection: $orientation, roll: request.settings.roll,
                                               horizontal: layout(.horizontal, document: document, request: request),
                                               vertical: layout(.vertical, document: document, request: request))
                    }
                    Section("Printer") {
                        PrinterControls(model: printerSetup)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 360)
                .disabled(printTask != nil)
            }
            Divider()
            footer
        }
        .frame(minWidth: 720, minHeight: 520)
        .navigationTitle(url.lastPathComponent)
        .task { await openPhoto() }
        .task(id: previewRequest) { await renderPreview(for: previewRequest) }
        .onDisappear { printTask?.cancel() }
    }

    private var previewPane: some View {
        VStack(spacing: 12) {
            if let preview = currentPreview {
                Image(decorative: preview.image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .overlay { Rectangle().strokeBorder(.secondary.opacity(0.4)) }
                    .accessibilityLabel("Monochrome print preview")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                let length = preview.raster.lengthMM.formatted(.number.precision(.fractionLength(0...1)))
                LabeledContent("Print length", value: "\(length) mm")
                    .font(.callout)
            } else if message == nil {
                ProgressView(document == nil ? "Opening photo…" : "Preparing preview…")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.4))
    }

    private var footer: some View {
        HStack {
            if printTask != nil { ProgressView().controlSize(.small) }
            if let message { Text(message).font(.callout) }
            Spacer()
            Button(printTask == nil ? "Close" : "Cancel Print") {
                if let printTask { printTask.cancel() } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
            Button("Print", action: printPhoto)
                .keyboardShortcut(.defaultAction)
                .disabled(currentPreview == nil || printerSetup.configuration.printer == nil ||
                          printerSetup.working || printTask != nil)
        }
        .padding(14)
    }

    private func layout(_ orientation: PhotoOrientation, document: PrintableDocument, request: Request) -> PhotoPrintLayout? {
        guard RollLengthChoice.accepts(request.paperLengthMM) else { return nil }
        return try? document.photoLayout(orientation: orientation, settings: request.settings,
                                         paperLengthMM: request.paperLengthMM)
    }

    private func openPhoto() async {
        guard document == nil else { return }
        do {
            let opened = try await Task.detached(priority: .userInitiated) {
                try PrintableDocument(url: url, kind: .image)
            }.value
            try Task.checkCancellation()
            if let original = opened.originalPhotoOrientation { orientation = original }
            document = opened
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
    }

    private func renderPreview(for request: Request?) async {
        guard !Task.isCancelled, let request, request == self.request, preview?.request != request,
              let document, printTask == nil else { return }
        preview = nil
        message = nil
        let work = Task.detached(priority: .userInitiated) {
            guard RollLengthChoice.accepts(request.paperLengthMM) else { throw RollLengthChoice.lengthError }
            let raster = try document.renderBandedRoll(page: 1, settings: request.settings,
                                                       paperLengthMM: request.paperLengthMM,
                                                       photoOrientation: request.orientation)
            try Task.checkCancellation()
            guard let image = raster.preview(maxDimension: 1600) else { throw PrintFailure.invalidRaster }
            return Preview(request: request, raster: raster, image: image)
        }

        do {
            let rendered = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, request == self.request, printTask == nil else { return }
            preview = rendered
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == self.request, printTask == nil else { return }
            message = error.localizedDescription
        }
    }

    private func printPhoto() {
        let configuration = printerSetup.configuration
        guard printTask == nil, !printerSetup.working, let printer = configuration.printer, let preview = currentPreview else { return }
        let engine = printerSetup.engine
        message = "Connecting to \(printer.name)…"
        printTask = Task {
            defer { printTask = nil }
            do {
                let session = try await engine.begin(configuration)
                do {
                    message = "Printing…"
                    try await engine.print(preview.raster, in: session)
                } catch {
                    await engine.end(session)
                    throw error
                }
                await engine.end(session)
                message = "The printer reported the job finished."
            } catch is CancellationError {
                message = "Print canceled."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
