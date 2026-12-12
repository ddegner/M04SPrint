import Foundation

public struct PrinterStatus: Sendable {
    public let coverClosed: Bool
    public let paperPresent: Bool?
    public let battery: Int?
}

public actor PrintEngine {
    private let link = BluetoothLink()
    private var owner: UUID?
    private var settings: PrintSettings?
    private var writeLimit = 0
    private var hardwareRevision: String?
    private var pageInProgress = false

    public init() {}

    public func scan() async throws -> [NearbyPrinter] {
        guard owner == nil else { throw PrintFailure.busy }
        return try await link.scan()
    }

    public func status(of selection: PrinterSelection) async throws -> PrinterStatus {
        guard owner == nil else { throw PrintFailure.busy }
        owner = UUID()
        do {
            _ = try await link.open(selection)
            let status = try await readStatus(readBattery: true)
            await release()
            return status
        } catch {
            await release()
            throw error
        }
    }

    public func begin(_ configuration: PrinterConfiguration) async throws -> UUID {
        guard owner == nil else { throw PrintFailure.busy }
        guard let selection = configuration.printer else { throw PrintFailure.noSelection }
        let session = UUID()
        owner = session
        do {
            writeLimit = try await link.open(selection)
            let status = try await readStatus(readBattery: false)
            guard status.coverClosed else { throw PrintFailure.coverOpen }
            guard status.paperPresent == true else { throw PrintFailure.paperOut }
            if case let .hardwareRevision(revision)? = try? await link.query(.hardwareRevision) {
                hardwareRevision = revision
            }
            try Task.checkCancellation()
            settings = configuration.settings
            return session
        } catch {
            await release()
            throw error
        }
    }

    public func print(_ page: RasterPage, in session: UUID,
                      isCanceled: @escaping @Sendable () -> Bool = { false }) async throws {
        guard owner == session, let settings else { throw PrintFailure.disconnected }
        guard !pageInProgress else { throw PrintFailure.busy }
        pageInProgress = true
        defer { pageInProgress = false }

        // The vendor's M04S driver disables LZO on Q171 and Q466.
        let supportsCompression = hardwareRevision.map { $0 != "Q171" && $0 != "Q466" } ?? false
        let stream = try M04SWire.packetStream(
            page: page, settings: settings, limit: writeLimit, supportsCompression: supportsCompression
        )
        let previousEnd = try await link.beginPage()
        var attemptedWrite = false
        do {
            // Paced writes have been tested on Q016 with compressed print data.
            if hardwareRevision == "Q016", stream.isCompressed, await link.supportsPacedWrites() {
                try Task.checkCancellation()
                if isCanceled() { throw CancellationError() }
                attemptedWrite = true
                try await link.writePaced(stream.packets, isCanceled: isCanceled)
            } else {
                for packet in stream.packets {
                    try Task.checkCancellation()
                    if isCanceled() { throw CancellationError() }
                    attemptedWrite = true
                    try await link.write(packet)
                }
            }
            // A compressed page can arrive before most of its paper has advanced.
            let lengthMM = Double(page.height) * 25.4 / Double(RollWidth.dpi)
            let printTimeout = max(18, lengthMM / 10 + 8)
            try await link.waitForEnd(after: previousEnd, timeout: printTimeout, isCanceled: isCanceled)
            if isCanceled() { throw CancellationError() }
        } catch where attemptedWrite {
            let reason = error is CancellationError ? "Printing was canceled after data was sent." : error.localizedDescription
            throw PrintFailure.uncertain(reason)
        }
    }

    public func end(_ session: UUID) async {
        guard owner == session, !pageInProgress else { return }
        await release()
    }

    private func readStatus(readBattery: Bool) async throws -> PrinterStatus {
        guard case let .coverClosed(closed) = try await link.query(.cover) else {
            throw PrintFailure.incompatible
        }
        var paper: Bool?
        if closed, case let .paperPresent(present) = try await link.query(.paper) {
            paper = present
        }
        var battery: Int?
        if readBattery, case let .battery(percent)? = try? await link.query(.battery) {
            battery = percent
        }
        return PrinterStatus(coverClosed: closed, paperPresent: paper, battery: battery)
    }

    private func release() async {
        settings = nil
        hardwareRevision = nil
        await link.close()
        owner = nil
    }
}
