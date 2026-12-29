import Foundation
import M04SCore
import OSLog

func macJobSettings(_ defaults: PrintSettings, quality: Int32, choice: (String) -> String?) -> PrintSettings {
    func selected<Value>(_ name: String, _ values: [String: Value]) -> Value? {
        choice(name).flatMap { values[$0] }
    }

    var settings = defaults
    // IPP Draft and High supply defaults that the M04S controls can override.
    if quality == 3 { settings.darkness = .light }
    if quality == 5 { settings.rendering = .photo }
    let toggle = ["off": false, "on": true]
    settings.rendering = selected("m04s-rendering", ["text": .text, "photo": .photo]) ?? settings.rendering
    settings.photoDither = selected("m04s-dithering", [
        "floyd-steinberg": .floydSteinberg, "atkinson": .atkinson, "blue-noise": .blueNoise
    ]) ?? settings.photoDither
    settings.photoTone = selected("m04s-photo-tone", [
        "standard": .standard, "lifted": .lifted, "calibrated-110": .calibrated110mm
    ]) ?? settings.photoTone
    settings.autoContrast = selected("m04s-auto-contrast", toggle) ?? settings.autoContrast
    settings.localContrast = selected("m04s-local-contrast", toggle) ?? settings.localContrast
    settings.darkness = selected("m04s-darkness", ["light": .light, "normal": .normal]) ?? settings.darkness
    settings.trimTrailingBlank = selected("m04s-trim-blank-paper", toggle) ?? settings.trimTrailingBlank
    settings.feed = selected("m04s-tear-off-feed", [
        "short": .short, "normal": .standard, "extra": .extra
    ]) ?? settings.feed
    return settings
}

private final class WorkerResult<Value>: @unchecked Sendable {
    private let ready = DispatchSemaphore(value: 0)
    private var result: Result<Value, Error>?

    func resolve(_ result: Result<Value, Error>) {
        self.result = result
        ready.signal()
    }

    func value() throws -> Value {
        ready.wait()
        return try result!.get()
    }
}

private struct MacRollLayout: Sendable {
    let paperLengthMM: Double?
    let photoOrientation: PhotoOrientation?

    init(lengthHundredthsMM: Int32, jobOptions: UnsafeRawPointer?) {
        let length = M04SIPPJobOption(jobOptions, "m04s-roll-length").map { String(cString: $0) }
        paperLengthMM = length == "paper-size" ? Double(lengthHundredthsMM) / 100 : nil
        let orientation = M04SIPPJobOption(jobOptions, "m04s-photo-orientation").map { String(cString: $0) }
        switch orientation {
        case "horizontal": photoOrientation = .horizontal
        case "vertical": photoOrientation = .vertical
        default: photoOrientation = nil
        }
    }
}

/// PAPPL makes synchronous job callbacks on its worker, separate from CoreBluetooth and SwiftUI.
final class MacPrintWorker: @unchecked Sendable {
    let engine = PrintEngine()
    private let lock = NSLock()
    private let log = Logger(subsystem: "com.daviddegner.m04sprint", category: "print")
    private var configuration: PrinterConfiguration
    private var jobs = [Int32: (session: UUID, settings: PrintSettings, layout: MacRollLayout)]()

    init(configuration: PrinterConfiguration) {
        self.configuration = configuration
    }

    func setConfiguration(_ value: PrinterConfiguration) -> Bool {
        lock.withLock {
            let rollChanged = configuration.settings.roll != value.settings.roll
            configuration = value
            return rollChanged
        }
    }

    private func configuration(width: Int32, quality: Int32, jobOptions: UnsafeRawPointer?) throws -> PrinterConfiguration {
        var options = lock.withLock { configuration }
        guard let expected = RollWidth(rawValue: Int(width)) else { throw PrintFailure.invalidRaster }
        guard expected == options.settings.roll else {
            throw PrintFailure.wrongRoll(requested: expected.label, loaded: options.settings.roll.label)
        }
        options.settings = macJobSettings(options.settings, quality: quality) { name in
            M04SIPPJobOption(jobOptions, name).map { String(cString: $0) }
        }
        return options
    }

    func begin(job: Int32, width: Int32, lengthHundredthsMM: Int32, quality: Int32, jobOptions: UnsafeRawPointer?) throws {
        let snapshot = try configuration(width: width, quality: quality, jobOptions: jobOptions)
        let layout = MacRollLayout(lengthHundredthsMM: lengthHundredthsMM, jobOptions: jobOptions)
        let session = try runOnWorker { try await self.engine.begin(snapshot) }
        lock.withLock { jobs[job] = (session, snapshot.settings, layout) }
    }

    func print(job: Int32, pointer: UnsafeMutableRawPointer, gray: Data, width: Int32, height: Int32) throws {
        guard let (session, settings, layout) = lock.withLock({ jobs[job] }) else {
            throw PrintFailure.disconnected
        }
        let address = UInt(bitPattern: pointer)
        let canceled: @Sendable () -> Bool = { M04SIPPJobCanceled(UnsafeMutableRawPointer(bitPattern: address)) }
        let page: RasterPage
        if let orientation = layout.photoOrientation {
            page = try Rasterizer.photoRollPage(gray: gray, width: Int(width), height: Int(height), settings: settings,
                                                orientation: orientation, paperLengthMM: layout.paperLengthMM,
                                                isCanceled: canceled)
        } else {
            page = try Rasterizer.laidOutPage(gray: gray, width: Int(width), height: Int(height), settings: settings)
        }
        try runOnWorker {
            try await self.engine.print(page, in: session, isCanceled: canceled)
        }
        log.notice("M04S reported the end of a page for IPP job \(job, privacy: .public).")
    }

    func printPDF(pointer: UnsafeMutableRawPointer, info: M04SIPPPDFInfo) throws {
        guard let path = info.path else { throw PrintFailure.invalidDocument }
        let snapshot = try configuration(width: info.rollMM, quality: info.quality, jobOptions: info.jobOptions)
        let layout = MacRollLayout(lengthHundredthsMM: info.lengthHundredthsMM, jobOptions: info.jobOptions)
        let document = try PrintableDocument(url: URL(fileURLWithPath: String(cString: path)), kind: .pdf)
        let first = max(1, Int(info.firstPage))
        let last = min(document.pageCount, Int(info.lastPage))
        let copies = Int(info.copies)
        guard first <= last, copies > 0, last - first + 1 <= Int(Int32.max) / copies else {
            throw PrintFailure.invalidDocument
        }
        M04SIPPSetPageCount(pointer, Int32((last - first + 1) * copies))
        let address = UInt(bitPattern: pointer)
        let canceled: @Sendable () -> Bool = { M04SIPPJobCanceled(UnsafeMutableRawPointer(bitPattern: address)) }
        try runOnWorker {
            var session: UUID?
            do {
                for _ in 0..<copies {
                    for index in first...last {
                        let page = try document.renderRollPDF(page: index, settings: snapshot.settings,
                                                              paperLengthMM: layout.paperLengthMM,
                                                              photoOrientation: layout.photoOrientation, isCanceled: canceled)
                        let activeSession: UUID
                        if let session {
                            activeSession = session
                        } else {
                            if canceled() { throw CancellationError() }
                            activeSession = try await self.engine.begin(snapshot)
                            session = activeSession
                        }
                        try await self.engine.print(page, in: activeSession, isCanceled: canceled)
                        M04SIPPPageCompleted(UnsafeMutableRawPointer(bitPattern: address), index == last)
                    }
                }
            } catch {
                if let session { await self.engine.end(session) }
                throw error
            }
            if let session { await self.engine.end(session) }
        }
    }

    func end(job: Int32) {
        guard let session = lock.withLock({ jobs.removeValue(forKey: job)?.session }) else { return }
        _ = try? runOnWorker { await self.engine.end(session) }
    }

    private func runOnWorker<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) throws -> Value {
        let completion = WorkerResult<Value>()
        Task.detached {
            do { completion.resolve(.success(try await body())) }
            catch { completion.resolve(.failure(error)) }
        }
        return try completion.value()
    }
}

private func worker(_ context: UnsafeMutableRawPointer?) -> MacPrintWorker? {
    context.map { Unmanaged<MacPrintWorker>.fromOpaque($0).takeUnretainedValue() }
}

private func ippResult(_ error: Error, _ message: UnsafeMutablePointer<CChar>?, _ capacity: Int32) -> Int32 {
    if let message, capacity > 0 {
        _ = error.localizedDescription.withCString { strlcpy(message, $0, Int(capacity)) }
    }
    switch error as? PrintFailure {
    case .paperOut: return Int32(M04SIPP_NO_PAPER)
    case .coverOpen: return Int32(M04SIPP_COVER_OPEN)
    case .wrongRoll, .invalidRaster, .invalidDocument, .rollPageTooLong: return Int32(M04SIPP_INVALID)
    case .uncertain: return Int32(M04SIPP_UNCERTAIN)
    default: return Int32(M04SIPP_OFFLINE)
    }
}

private enum MacQueuePaperDefault {
    private static let pdfFilter = "*cupsFilter2: \"application/pdf application/pdf 0 -\""

    static func synchronize(roll: RollWidth, address: String) -> Bool {
        let prefix = "device for "
        let suffix = ": \(address)"
        guard let destinations = localCUPS("/usr/bin/lpstat", ["-v"]) else { return false }
        let size = "\(roll.rawValue)x100mm"
        var updated = true
        for entry in destinations.split(separator: "\n") where entry.hasPrefix(prefix) && entry.hasSuffix(suffix) {
            let name = String(entry.dropFirst(prefix.count).dropLast(suffix.count))
            if !updateQueue(name, roll: roll, defaultSize: size) { updated = false }
        }
        return updated
    }

    private static func updateQueue(_ name: String, roll: RollWidth, defaultSize: String) -> Bool {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return false }
        let installed = URL(fileURLWithPath: "/private/etc/cups/ppd").appending(path: "\(name).ppd")
        guard let description = try? String(contentsOf: installed, encoding: .isoLatin1),
              let rollDescription = configuredPPD(description, roll: roll),
              let bytes = rollDescription.data(using: .isoLatin1) else { return false }
        var arguments = ["-p", name, "-o", "PageSize=\(defaultSize)", "-o", "fit-to-page-default=true"]
        if rollDescription == description {
            return localCUPS("/usr/sbin/lpadmin", arguments) != nil
        }

        let updated = FileManager.default.temporaryDirectory.appending(path: "m04s-roll-\(UUID()).ppd")
        defer { try? FileManager.default.removeItem(at: updated) }
        do { try bytes.write(to: updated, options: .atomic) } catch { return false }
        arguments += ["-P", updated.path]
        return localCUPS("/usr/sbin/lpadmin", arguments) != nil
    }

    static func configuredPPD(_ description: String, roll: RollWidth) -> String? {
        var lines = description.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("*OpenUI *PageSize:") }),
              let end = lines[start...].firstIndex(where: { $0.hasPrefix("*CustomPageSize True:") }) else { return nil }

        let rollMM = roll.rawValue
        let width = points(rollMM)
        let margin = points(3)
        let paperSizes = [50, 100, 150]
        var media = [String]()
        for option in ["PageSize", "PageRegion"] {
            media.append("*OpenUI *\(option): PickOne")
            media.append("*OrderDependency: 10 AnySetup *\(option)")
            media.append("*Default\(option): \(rollMM)x100mm")
            for length in paperSizes {
                media.append("*\(option) \(rollMM)x\(length)mm: \"<</PageSize[\(width) \(points(length))]>>setpagedevice\"")
            }
            media.append("*CloseUI: *\(option)")
        }
        media.append("*DefaultImageableArea: \(rollMM)x100mm")
        media.append("*DefaultPaperDimension: \(rollMM)x100mm")
        for length in paperSizes {
            let size = "\(rollMM)x\(length)mm"
            media.append("*ImageableArea \(size): \"\(margin) 0 \(points(rollMM - 3)) \(points(length))\"")
            media.append("*PaperDimension \(size): \"\(width) \(points(length))\"")
        }
        media += [
            "*HWMargins: \"\(margin) 0 \(margin) 0\"",
            "*ParamCustomPageSize Width: 1 points \(width) \(width)",
            "*ParamCustomPageSize Height: 2 points \(points(10)) \(points(Int(M04SIPP_MAX_LENGTH_MM)))",
            "*ParamCustomPageSize WidthOffset: 3 points 0 0",
            "*ParamCustomPageSize HeightOffset: 4 points 0 0",
            "*ParamCustomPageSize Orientation: 5 int 0 3",
            "*CustomPageSize True: \"pop pop pop <</PageSize[5 -2 roll]/ImagingBBox null>>setpagedevice\""
        ]
        lines.replaceSubrange(start...end, with: media)
        if !lines.contains(pdfFilter), let firstFilter = lines.firstIndex(where: { $0.hasPrefix("*cupsFilter2:") }) {
            lines.insert(pdfFilter, at: firstFilter)
        }
        return lines.joined(separator: "\n")
    }

    private static func points(_ millimeters: Int) -> String {
        String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), Double(millimeters) * 72 / 25.4)
    }

    private static func localCUPS(_ path: String, _ arguments: [String]) -> String? {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: path)
        command.arguments = ["-h", "/private/var/run/cupsd"] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        command.environment = environment
        let output = Pipe()
        command.standardOutput = output
        command.standardError = FileHandle.nullDevice
        command.standardInput = FileHandle.nullDevice
        do { try command.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        return command.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}

@MainActor
final class MacPrintService: ObservableObject {
    static let address = "ipp://127.0.0.1:8631/ipp/print"
    let settings: SettingsModel
    @Published private(set) var message = ""
    @Published private(set) var paperDefaultError: String?
    private let printWorker: MacPrintWorker
    private let queueUpdates = DispatchQueue(label: "com.daviddegner.m04sprint.queue-updates")
    private var server: OpaquePointer?

    var printerIsIdle: Bool { M04SIPPIsIdle(server) }

    func macQueueIsIdle() async -> Bool {
        let address = Self.address
        return await withCheckedContinuation { continuation in
            queueUpdates.async {
                continuation.resume(returning: M04SMacQueueIsIdle(address))
            }
        }
    }

    init() {
        let store = ConfigurationStore()
        printWorker = MacPrintWorker(configuration: store.load())
        settings = SettingsModel(store: store, engine: printWorker.engine)
        settings.onChange = { [weak self] configuration in
            guard let self else { return }
            let rollChanged = self.printWorker.setConfiguration(configuration)
            guard rollChanged, let server = self.server else { return }
            let roll = configuration.settings.roll
            guard M04SIPPSetRoll(server, Int32(roll.rawValue)) else {
                self.paperDefaultError = "The Mac print service could not change its loaded roll."
                return
            }
            self.synchronizePaperDefault(roll)
        }
    }

    func start() {
        guard server == nil else { return }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "M04S Print", directoryHint: .isDirectory)
        let spool = folder.appending(path: "Spool", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            message = "The printer queue folder could not be created. \(error.localizedDescription)"
            return
        }
        let log = folder.appending(path: "IPP.log")
        server = M04SIPPCreate(
            spool.path, log.path, 8631, Int32(settings.configuration.settings.roll.rawValue),
            Unmanaged.passUnretained(printWorker).toOpaque(),
            { context, id, width, length, quality, jobOptions, message, capacity in
                guard let worker = worker(context) else { return Int32(M04SIPP_OFFLINE) }
                do {
                    try worker.begin(job: id, width: width, lengthHundredthsMM: length, quality: quality, jobOptions: jobOptions)
                    return Int32(M04SIPP_OK)
                } catch { return ippResult(error, message, capacity) }
            },
            { context, job, id, bytes, width, height, message, capacity in
                guard let worker = worker(context), let job, let bytes else { return Int32(M04SIPP_INVALID) }
                do {
                    let gray = Data(bytes: bytes, count: Int(width) * Int(height))
                    try worker.print(job: id, pointer: job, gray: gray, width: width, height: height)
                    return Int32(M04SIPP_OK)
                } catch { return ippResult(error, message, capacity) }
            },
            { context, id in worker(context)?.end(job: id) },
            { context, job, info, message, capacity in
                guard let worker = worker(context), let job, let info else { return Int32(M04SIPP_INVALID) }
                do {
                    try worker.printPDF(pointer: job, info: info.pointee)
                    return Int32(M04SIPP_OK)
                } catch { return ippResult(error, message, capacity) }
            }
        )
        guard let server else {
            message = "The print service could not start on port 8631."
            return
        }
        let address = UInt(bitPattern: server)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            M04SIPPRun(OpaquePointer(bitPattern: address))
            Task { @MainActor in self?.message = "The Mac print service is stopped." }
        }
        message = "Mac print service is running."
        synchronizePaperDefault(settings.configuration.settings.roll)
    }

    private func synchronizePaperDefault(_ roll: RollWidth) {
        let address = Self.address
        queueUpdates.async { [weak self] in
            let updated = MacQueuePaperDefault.synchronize(roll: roll, address: address)
            Task { @MainActor in
                guard let self, self.settings.configuration.settings.roll == roll else { return }
                self.paperDefaultError = updated ? nil : "The Mac queue could not update its paper default. Choose a \(roll.label) paper size when printing."
            }
        }
    }
}
