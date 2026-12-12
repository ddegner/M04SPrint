import CoreBluetooth
import Foundation

/// CoreBluetooth objects and pending continuations stay on the delegate queue.
final class BluetoothLink: NSObject, @unchecked Sendable {
    private final class Request<Value> {
        let id: UUID
        let continuation: CheckedContinuation<Value, Error>

        init(id: UUID, continuation: CheckedContinuation<Value, Error>) {
            self.id = id
            self.continuation = continuation
        }
    }

    private final class PacedWrite {
        // Limit both the burst rate and the number of writes awaiting the BLE bridge.
        static let packetsPerBurst = 3
        static let burstInterval = DispatchTimeInterval.milliseconds(50)

        let request: Request<Void>
        let packets: [Data]
        let isCanceled: @Sendable () -> Bool
        var nextPacket = 0
        var acknowledged = 0
        var burstStart = DispatchTime.now()
        var burstCount = 0
        var wakeupScheduled = false
        var lastProgress = DispatchTime.now()

        init(request: Request<Void>, packets: [Data], isCanceled: @escaping @Sendable () -> Bool) {
            self.request = request
            self.packets = packets
            self.isCanceled = isCanceled
        }
    }

    enum Query: UInt8 {
        case cover = 0x12
        case paper = 0x11
        case battery = 0x08
        case hardwareRevision = 0x09

        var description: String {
            switch self {
            case .cover: "checking the cover"
            case .paper: "checking the roll"
            case .battery: "checking the battery"
            case .hardwareRevision: "checking the printer revision"
            }
        }

        func matches(_ event: M04SEvent) -> Bool {
            switch (self, event) {
            case (.cover, .coverClosed), (.paper, .paperPresent), (.battery, .battery),
                 (.hardwareRevision, .hardwareRevision): true
            default: false
            }
        }
    }

    private let queue = DispatchQueue(label: "com.daviddegner.m04sprint.bluetooth")
    private let isAppExtension = Bundle.main.bundleURL.pathExtension == "appex"
    private let advertisedService = CBUUID(string: "FEE7")
    private let printService = CBUUID(string: "FF00")
    private let writerID = CBUUID(string: "FF02")
    private let statusID = CBUUID(string: "FF01")
    private let bridgeStatusID = CBUUID(string: "FF03")

    private var central: CBCentralManager?
    private var scanRequest: Request<[NearbyPrinter]>?
    private var openRequest: Request<Int>?
    private var openingSelection: PrinterSelection?
    private var discoveryStarted = false
    private var nearby: [UUID: NearbyPrinter] = [:]
    private var device: CBPeripheral?
    private var writer: CBCharacteristic?
    private var notificationsPending = Set<CBUUID>()
    private var queryRequest: (Query, Request<M04SEvent>)?
    private var writeRequest: Request<Void>?
    private var pacedWrite: PacedWrite?
    private var bridgeWindow = 0
    private var bridgePacketSize = 0
    private var pendingQueryGrants = 0
    private var endRequest: Request<Void>?
    private var closing: (CBPeripheral, CheckedContinuation<Void, Never>)?
    private var canceledBeforeStart = Set<UUID>()
    private var coverClosed: Bool?
    private var paperPresent: Bool?
    private var endCount = 0

    func scan() async throws -> [NearbyPrinter] {
        try await submit { request in
            guard self.scanRequest == nil, self.openRequest == nil, self.device == nil, self.closing == nil else {
                request.continuation.resume(throwing: PrintFailure.busy)
                return
            }
            self.scanRequest = request
            self.nearby = [:]
            self.startDiscoveryWhenReady()
            self.timeout(request.id, after: 22, error: .timeout("starting Bluetooth discovery"))
        }
    }

    func open(_ selection: PrinterSelection) async throws -> Int {
        try await submit { request in
            guard self.scanRequest == nil, self.openRequest == nil, self.device == nil, self.closing == nil else {
                request.continuation.resume(throwing: PrintFailure.busy)
                return
            }
            self.openRequest = request
            self.openingSelection = selection
            self.coverClosed = nil
            self.paperPresent = nil
            self.endCount = 0
            self.startDiscoveryWhenReady()
            self.timeout(request.id, after: 22, error: .unavailable)
        }
    }

    func query(_ type: Query) async throws -> M04SEvent {
        try await submit { request in
            guard let device = self.device, let writer = self.writer, device.state == .connected else {
                request.continuation.resume(throwing: PrintFailure.disconnected)
                return
            }
            guard self.queryRequest == nil, self.writeRequest == nil, self.pacedWrite == nil,
                  device.canSendWriteWithoutResponse else {
                request.continuation.resume(throwing: PrintFailure.busy)
                return
            }
            self.queryRequest = (type, request)
            self.pendingQueryGrants += 1
            device.writeValue(Data([0x1f, 0x11, type.rawValue]), for: writer, type: .withoutResponse)
            self.timeout(request.id, after: type == .hardwareRevision ? 1 : 5, error: .timeout(type.description))
        }
    }

    func beginPage() async throws -> Int {
        try await submit { request in
            do {
                try self.checkReadyToPrint()
                request.continuation.resume(returning: self.endCount)
            } catch {
                request.continuation.resume(throwing: error)
            }
        }
    }

    func write(_ packet: Data) async throws {
        try await submit { (request: Request<Void>) in
            do {
                try self.checkReadyToPrint()
            } catch {
                request.continuation.resume(throwing: error)
                return
            }
            guard let device = self.device, let writer = self.writer,
                  self.writeRequest == nil, self.queryRequest == nil, self.pacedWrite == nil else {
                request.continuation.resume(throwing: PrintFailure.busy)
                return
            }
            self.writeRequest = request
            device.writeValue(packet, for: writer, type: .withResponse)
            self.timeout(request.id, after: 6, error: .timeout("sending print data"))
        }
    }

    func supportsPacedWrites() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.bridgeWindow >= PacedWrite.packetsPerBurst
                    && self.bridgePacketSize >= M04SWire.maximumChunkSize
                    && self.pendingQueryGrants == 0)
            }
        }
    }

    func writePaced(_ packets: [Data], isCanceled: @escaping @Sendable () -> Bool) async throws {
        try await submit { (request: Request<Void>) in
            guard self.pacedWrite == nil, self.writeRequest == nil, self.queryRequest == nil else {
                request.continuation.resume(throwing: PrintFailure.busy)
                return
            }
            let transfer = PacedWrite(request: request, packets: packets, isCanceled: isCanceled)
            self.pacedWrite = transfer
            self.pumpPacedWrite()
            self.watchPacedWrite(transfer.request.id)
        }
    }

    func waitForEnd(after previous: Int, timeout: TimeInterval,
                    isCanceled: @escaping @Sendable () -> Bool) async throws {
        try await submit { (request: Request<Void>) in
            do {
                if isCanceled() { throw CancellationError() }
                try self.checkReadyToPrint()
            } catch {
                request.continuation.resume(throwing: error)
                return
            }
            if self.endCount > previous {
                request.continuation.resume()
            } else {
                self.endRequest = request
                self.timeout(request.id, after: timeout, error: .timeout("waiting for the end of the print"))
                self.watchEndCancellation(request.id, isCanceled: isCanceled)
            }
        }
    }

    private func watchEndCancellation(_ id: UUID, isCanceled: @escaping @Sendable () -> Bool) {
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, self.endRequest?.id == id else { return }
            if isCanceled() {
                _ = self.failRequest(id, with: CancellationError())
            } else {
                self.watchEndCancellation(id, isCanceled: isCanceled)
            }
        }
    }

    func close() async {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let peripheral = self.device else {
                    continuation.resume()
                    return
                }
                self.clearDevice()
                guard peripheral.state == .connected || peripheral.state == .connecting else {
                    continuation.resume()
                    return
                }
                self.closing = (peripheral, continuation)
                self.central?.cancelPeripheralConnection(peripheral)
                self.queue.asyncAfter(deadline: .now() + 2) {
                    self.finishClosing(peripheral)
                }
            }
        }
    }

    private func submit<Value>(_ start: @escaping (Request<Value>) -> Void) async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if self.canceledBeforeStart.remove(id) != nil {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        start(Request(id: id, continuation: continuation))
                    }
                }
            }
        } onCancel: {
            self.queue.async {
                if !self.failRequest(id, with: CancellationError()) {
                    self.canceledBeforeStart.insert(id)
                    self.queue.asyncAfter(deadline: .now() + 30) {
                        self.canceledBeforeStart.remove(id)
                    }
                }
            }
        }
    }

    private func timeout(_ id: UUID, after seconds: TimeInterval, error: PrintFailure) {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            _ = self?.failRequest(id, with: error)
        }
    }

    @discardableResult
    private func failRequest(_ id: UUID, with error: Error) -> Bool {
        if let request = scanRequest, request.id == id {
            scanRequest = nil
            stopDiscovery()
            request.continuation.resume(throwing: error)
        } else if let request = openRequest, request.id == id {
            failOpen(request, with: error)
        } else if let (_, request) = queryRequest, request.id == id {
            queryRequest = nil
            request.continuation.resume(throwing: error)
        } else if let request = writeRequest, request.id == id {
            writeRequest = nil
            request.continuation.resume(throwing: error)
        } else if let transfer = pacedWrite, transfer.request.id == id {
            pacedWrite = nil
            transfer.request.continuation.resume(throwing: error)
        } else if let request = endRequest, request.id == id {
            endRequest = nil
            request.continuation.resume(throwing: error)
        } else {
            return false
        }
        return true
    }

    private func failOpen(_ request: Request<Int>, with error: Error) {
        openRequest = nil
        openingSelection = nil
        stopDiscovery()
        if let device {
            central?.cancelPeripheralConnection(device)
        }
        clearDevice()
        request.continuation.resume(throwing: error)
    }

    private func stopDiscovery() {
        if discoveryStarted, central?.state == .poweredOn {
            central?.stopScan()
        }
        discoveryStarted = false
    }

    private func clearDevice() {
        device = nil
        writer = nil
        notificationsPending = []
        bridgeWindow = 0
        bridgePacketSize = 0
        pendingQueryGrants = 0
        coverClosed = nil
        paperPresent = nil
    }

    private func finishClosing(_ peripheral: CBPeripheral) {
        guard let (pending, continuation) = closing, pending === peripheral else { return }
        closing = nil
        continuation.resume()
    }

    private func checkReadyToPrint() throws {
        guard let device, device.state == .connected, writer != nil else { throw PrintFailure.disconnected }
        guard coverClosed == true else { throw PrintFailure.coverOpen }
        guard paperPresent == true else { throw PrintFailure.paperOut }
    }

    private func pumpPacedWrite() {
        guard let transfer = pacedWrite else { return }
        do {
            try checkReadyToPrint()
            if transfer.isCanceled() { throw CancellationError() }
        } catch {
            failRequest(transfer.request.id, with: error)
            return
        }
        guard let device, let writer else { return }
        let now = DispatchTime.now()
        let interval = PacedWrite.burstInterval
        if now >= transfer.burstStart + interval {
            transfer.burstStart = now
            transfer.burstCount = 0
        }
        while transfer.nextPacket < transfer.packets.count, transfer.burstCount < PacedWrite.packetsPerBurst,
              transfer.nextPacket - transfer.acknowledged < bridgeWindow, device.canSendWriteWithoutResponse {
            let packet = transfer.packets[transfer.nextPacket]
            transfer.nextPacket += 1
            transfer.burstCount += 1
            transfer.lastProgress = .now()
            device.writeValue(packet, for: writer, type: .withoutResponse)
        }
        if transfer.nextPacket < transfer.packets.count, transfer.burstCount == PacedWrite.packetsPerBurst,
           !transfer.wakeupScheduled {
            transfer.wakeupScheduled = true
            queue.asyncAfter(deadline: transfer.burstStart + interval) { [weak self, weak transfer] in
                guard let self, let transfer, self.pacedWrite === transfer else { return }
                transfer.wakeupScheduled = false
                self.pumpPacedWrite()
            }
        }
    }

    private func watchPacedWrite(_ id: UUID) {
        guard let transfer = pacedWrite, transfer.request.id == id else { return }
        let deadline = transfer.lastProgress + .seconds(6)
        if deadline <= .now() {
            failRequest(id, with: PrintFailure.timeout("sending print data"))
        } else {
            queue.asyncAfter(deadline: deadline) { [weak self] in self?.watchPacedWrite(id) }
        }
    }

    private func receiveBridgeStatus(_ data: Data) {
        let bytes = Array(data.prefix(3))
        if bytes.count == 3, bytes[0] == 2 {
            bridgePacketSize = Int(bytes[1]) | Int(bytes[2]) << 8
            return
        }
        guard bytes.count == 2, bytes[0] == 1, bytes[1] > 0 else { return }
        var grants = Int(bytes[1])
        if bridgeWindow == 0, grants >= PacedWrite.packetsPerBurst {
            bridgeWindow = min(grants, 7)
            return
        }
        let queryGrants = min(pendingQueryGrants, grants)
        pendingQueryGrants -= queryGrants
        grants -= queryGrants
        guard let transfer = pacedWrite, grants > 0, transfer.nextPacket > transfer.acknowledged else { return }
        transfer.acknowledged = min(transfer.nextPacket, transfer.acknowledged + grants)
        transfer.lastProgress = .now()
        if transfer.acknowledged == transfer.packets.count {
            pacedWrite = nil
            transfer.request.continuation.resume()
        } else {
            pumpPacedWrite()
        }
    }

    private func startDiscoveryWhenReady() {
        if central == nil {
            central = CBCentralManager(delegate: self, queue: queue, options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ])
        }
        guard let central else { return }
        let failure: PrintFailure?
        switch central.state {
        case .poweredOn:
            failure = nil
        case .unauthorized where CBManager.authorization != .notDetermined:
            failure = .bluetoothPermission
        case .poweredOff:
            failure = .bluetoothOff
        case .unsupported:
            failure = .bluetoothUnavailable
        default:
            return
        }
        if let failure {
            failPending(with: failure)
            return
        }

        guard !discoveryStarted, device == nil, scanRequest != nil || openRequest != nil else { return }
        if let selection = openingSelection {
            let connected = central.retrieveConnectedPeripherals(withServices: [printService])
                .first { $0.identifier == selection.id }
            let known = connected ?? (isAppExtension ? central.retrievePeripherals(withIdentifiers: [selection.id]).first : nil)
            if let known {
                connect(known, using: central)
                return
            }
        }

        discoveryStarted = true
        // The Share action needs a service-filtered scan. The M04S advertises FEE7.
        let services = isAppExtension ? [advertisedService] : nil
        let options = isAppExtension ? nil : [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        central.scanForPeripherals(withServices: services, options: options)
        if let request = scanRequest {
            let scanDuration: TimeInterval = isAppExtension ? 12 : 6
            queue.asyncAfter(deadline: .now() + scanDuration) {
                guard self.scanRequest?.id == request.id else { return }
                self.stopDiscovery()
                self.scanRequest = nil
                request.continuation.resume(returning: self.nearby.values.sorted { $0.signal > $1.signal })
            }
        }
    }

    private func connect(_ peripheral: CBPeripheral, using central: CBCentralManager) {
        stopDiscovery()
        device = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    private func failPending(with error: Error) {
        let ids = [scanRequest?.id, openRequest?.id, queryRequest?.1.id,
                   writeRequest?.id, pacedWrite?.request.id, endRequest?.id]
        for id in ids.compactMap({ $0 }) { failRequest(id, with: error) }
    }

    private func discoveredName(_ peripheral: CBPeripheral, advertisement: [String: Any]) -> String? {
        let names = [advertisement[CBAdvertisementDataLocalNameKey] as? String, peripheral.name].compactMap { $0 }
        return names.first { name in
            let normalized = name.uppercased().filter { $0.isLetter || $0.isNumber }
            return normalized.hasPrefix("M04S") || normalized.hasPrefix("PHOMEMOM04S")
        }
    }
}

extension BluetoothLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        startDiscoveryWhenReady()
        if central.state != .poweredOn, openRequest == nil, device != nil {
            failPending(with: PrintFailure.disconnected)
            clearDevice()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard discoveryStarted else { return }
        if openingSelection?.id == peripheral.identifier {
            connect(peripheral, using: central)
        } else if scanRequest != nil, let name = discoveredName(peripheral, advertisement: advertisementData) {
            nearby[peripheral.identifier] = NearbyPrinter(
                selection: PrinterSelection(id: peripheral.identifier, name: name), signal: rssi.intValue
            )
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard device === peripheral, openRequest != nil else { return }
        peripheral.discoverServices([printService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        finishClosing(peripheral)
        guard device === peripheral else { return }
        failPending(with: PrintFailure.unavailable)
        clearDevice()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        finishClosing(peripheral)
        guard device === peripheral else { return }
        failPending(with: PrintFailure.disconnected)
        clearDevice()
    }
}

extension BluetoothLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peripheral, let request = openRequest else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == printService }) else {
            failOpen(request, with: PrintFailure.incompatible)
            return
        }
        peripheral.discoverCharacteristics([writerID, statusID, bridgeStatusID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === peripheral, let request = openRequest else { return }
        guard error == nil,
              let writer = service.characteristics?.first(where: { $0.uuid == writerID }),
              writer.properties.contains([.write, .writeWithoutResponse]),
              let status = service.characteristics?.first(where: { $0.uuid == statusID }),
              status.properties.contains(.notify) else {
            failOpen(request, with: PrintFailure.incompatible)
            return
        }
        self.writer = writer
        let subscriptions = (service.characteristics ?? []).filter {
            ($0.uuid == statusID || $0.uuid == bridgeStatusID) && $0.properties.contains(.notify)
        }
        notificationsPending = Set(subscriptions.map(\.uuid))
        for characteristic in subscriptions {
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard device === peripheral, let request = openRequest, notificationsPending.remove(characteristic.uuid) != nil
        else { return }
        if characteristic.uuid == statusID, !characteristic.isNotifying {
            failOpen(request, with: PrintFailure.incompatible)
            return
        }
        guard notificationsPending.isEmpty else { return }
        openingSelection = nil
        openRequest = nil
        request.continuation.resume(returning: min(
            peripheral.maximumWriteValueLength(for: .withoutResponse),
            peripheral.maximumWriteValueLength(for: .withResponse)
        ))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, characteristic.uuid == writerID, let request = writeRequest else { return }
        writeRequest = nil
        if let error {
            request.continuation.resume(throwing: PrintFailure.transport(error.localizedDescription))
        } else {
            request.continuation.resume()
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard device === peripheral else { return }
        pumpPacedWrite()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral, error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == bridgeStatusID {
            receiveBridgeStatus(value)
            return
        }
        guard characteristic.uuid == statusID, let event = M04SEvent(status: value) else { return }

        switch event {
        case let .coverClosed(closed):
            coverClosed = closed
            if !closed { interruptWriteAndEnd(with: .coverOpen) }
        case let .paperPresent(present):
            paperPresent = present
            if !present { interruptWriteAndEnd(with: .paperOut) }
        case .end:
            endCount += 1
            if let request = endRequest {
                endRequest = nil
                request.continuation.resume()
            }
        case .battery, .hardwareRevision:
            break
        }

        if let (type, request) = queryRequest, type.matches(event) {
            queryRequest = nil
            request.continuation.resume(returning: event)
        }
    }

    private func interruptWriteAndEnd(with error: PrintFailure) {
        for id in [writeRequest?.id, pacedWrite?.request.id, endRequest?.id].compactMap({ $0 }) {
            failRequest(id, with: error)
        }
    }
}
