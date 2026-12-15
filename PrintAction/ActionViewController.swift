import Foundation
import M04SCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ActionViewController: UIViewController {
    private var model: PrintActionModel?

    override func viewDidLoad() {
        super.viewDidLoad()

        let provider = (extensionContext?.inputItems as? [NSExtensionItem])?
            .flatMap { $0.attachments ?? [] }.first
        let engine = PrintEngine()
        let printerSetup = SettingsModel(store: try? .phone(), engine: engine)
        let model = PrintActionModel(provider: provider, engine: engine, settings: printerSetup.settings)
        self.model = model

        let hosting = UIHostingController(rootView: PrintActionView(model: model, printerSetup: printerSetup) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: [])
        })
        addChild(hosting)
        let content = hosting.view!
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model?.cancelPrinting()
    }
}

@MainActor
final class PrintActionModel: ObservableObject {
    struct PreviewRequest: Equatable, Sendable {
        let settings: PrintSettings
        let page: Int
        let paperLengthMM: Double?
        let photoOrientation: PhotoOrientation?

        var hasValidLength: Bool { RollLengthChoice.accepts(paperLengthMM) }
    }

    @Published var settings: PrintSettings {
        didSet { if settings != oldValue { invalidatePreview() } }
    }
    @Published var startPage = 1 {
        didSet { if startPage != oldValue { invalidatePreview() } }
    }
    @Published var rollLength: RollLengthChoice = .automatic {
        didSet { if rollLength != oldValue { invalidatePreview() } }
    }
    @Published var customLengthMM = 100.0 {
        didSet { if rollLength == .custom, customLengthMM != oldValue { invalidatePreview() } }
    }
    @Published var photoOrientation: PhotoOrientation = .horizontal {
        didSet { if photoOrientation != oldValue { invalidatePreview() } }
    }
    @Published var lastPage = 1
    @Published var copies = 1
    @Published private(set) var pageCount = 0
    @Published private(set) var preview: CGImage?
    @Published private(set) var loading = true
    @Published private(set) var printing = false
    @Published private(set) var finished = false
    @Published private(set) var message = "Opening the shared item…"

    private let provider: NSItemProvider?
    private let engine: PrintEngine
    private var document: PrintableDocument?
    private var job: Task<Void, Never>?
    private var previewRaster: RasterPage?

    var canPrint: Bool { document != nil && previewRaster != nil && preview != nil && !printing && !finished }
    var isPhoto: Bool { document?.originalPhotoOrientation != nil }
    var printedLengthMM: Double? { previewRaster?.lengthMM }
    var previewRequest: PreviewRequest? {
        guard document != nil else { return nil }
        return PreviewRequest(settings: settings, page: startPage,
                              paperLengthMM: rollLength.paperLength(customLength: customLengthMM),
                              photoOrientation: isPhoto ? photoOrientation : nil)
    }

    func photoLayout(for orientation: PhotoOrientation) -> PhotoPrintLayout? {
        guard let document, let request = previewRequest, request.hasValidLength else { return nil }
        return try? document.photoLayout(orientation: orientation, settings: request.settings,
                                         paperLengthMM: request.paperLengthMM)
    }

    private func invalidatePreview() {
        previewRaster = nil
        preview = nil
    }

    init(provider: NSItemProvider?, engine: PrintEngine, settings: PrintSettings) {
        self.provider = provider
        self.engine = engine
        self.settings = settings
    }

    deinit {
        job?.cancel()
        if let document { try? FileManager.default.removeItem(at: document.url) }
    }

    func load() async {
        guard document == nil else { return }
        defer { loading = false }
        var copiedFile: URL?
        do {
            guard let provider else { throw PrintFailure.invalidDocument }

            let type: UTType
            let kind: PrintableDocument.Kind
            if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                type = .pdf
                kind = .pdf
            } else {
                guard let imageType = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) })
                else { throw PrintFailure.invalidDocument }
                type = imageType
                kind = .image
            }

            let file = try await Self.copyFile(from: provider, type: type)
            copiedFile = file
            let document = try await Task.detached(priority: .userInitiated) {
                try PrintableDocument(url: file, kind: kind)
            }.value
            try Task.checkCancellation()
            self.document = document
            copiedFile = nil
            if let original = document.originalPhotoOrientation { photoOrientation = original }
            pageCount = document.pageCount
            lastPage = pageCount
            message = ""
        } catch {
            if let copiedFile { try? FileManager.default.removeItem(at: copiedFile) }
            message = error.localizedDescription
        }
    }

    func renderPreview(for request: PreviewRequest?) async {
        guard !Task.isCancelled, let request, request == previewRequest, let document, !printing, !finished else { return }
        message = ""
        let work = Task.detached(priority: .userInitiated) {
            guard request.hasValidLength else { throw RollLengthChoice.lengthError }
            let raster = try document.renderBandedRoll(page: request.page, settings: request.settings,
                                                       paperLengthMM: request.paperLengthMM,
                                                       photoOrientation: request.photoOrientation)
            try Task.checkCancellation()
            guard let image = raster.preview(maxDimension: 1600) else { throw PrintFailure.invalidRaster }
            return (raster, image)
        }
        do {
            let (raster, image) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, request == previewRequest, !printing, !finished else { return }
            previewRaster = raster
            preview = image
            message = ""
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == previewRequest, !printing, !finished else { return }
            invalidatePreview()
            message = error.localizedDescription
        }
    }

    func printDocument(using selection: PrinterSelection) {
        guard canPrint, let document, let previewRaster, let request = previewRequest else { return }
        var configuration = PrinterConfiguration()
        configuration.printer = selection
        configuration.settings = request.settings
        let pages = request.page...lastPage
        let copies = copies
        printing = true
        finished = false
        message = "Connecting to \(selection.name)…"
        job = Task {
            defer {
                printing = false
                job = nil
            }
            var printedPages = 0
            do {
                let session = try await engine.begin(configuration)
                do {
                    for copy in 1...copies {
                        for page in pages {
                            try Task.checkCancellation()
                            message = copies > 1 ? "Printing page \(page), copy \(copy)…" : "Printing page \(page)…"
                            let raster: RasterPage
                            if page == pages.lowerBound {
                                raster = previewRaster
                            } else {
                                let rendering = Task.detached(priority: .userInitiated) {
                                    try document.renderBandedRoll(page: page, settings: request.settings,
                                                                  paperLengthMM: request.paperLengthMM,
                                                                  photoOrientation: request.photoOrientation)
                                }
                                raster = try await withTaskCancellationHandler {
                                    try await rendering.value
                                } onCancel: { rendering.cancel() }
                            }
                            try await engine.print(raster, in: session)
                            printedPages += 1
                        }
                    }
                    await engine.end(session)
                } catch {
                    await engine.end(session)
                    throw error
                }
                finished = true
                message = "The printer reported the job finished."
            } catch is CancellationError {
                message = printedPages == 0 ? "Print canceled." : "Print canceled after \(printedPages) pages."
            } catch {
                message = error.localizedDescription
                if printedPages > 0 {
                    message += " \(printedPages) pages finished before the error."
                }
            }
        }
    }

    func cancelPrinting() { job?.cancel() }

    private static func copyFile(from provider: NSItemProvider, type: UTType) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { source, error in
                do {
                    guard let source else { throw error ?? PrintFailure.invalidDocument }
                    let target = FileManager.default.temporaryDirectory
                        .appending(path: UUID().uuidString)
                        .appendingPathExtension(type.preferredFilenameExtension ?? "data")
                    try FileManager.default.copyItem(at: source, to: target)
                    continuation.resume(returning: target)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
