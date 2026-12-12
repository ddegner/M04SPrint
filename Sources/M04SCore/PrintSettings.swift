import Foundation

public enum RollWidth: Int, Codable, CaseIterable, Identifiable, Sendable {
    case narrow = 53
    case medium = 80
    case wide = 110

    public static let dpi = 300
    public static let maximumLengthMM = 300

    public var id: Int { rawValue }
    public var label: String { "\(rawValue) mm" }
    public var dots: Int {
        switch self {
        case .narrow: 600
        case .medium: 896
        case .wide: 1232
        }
    }
    public var rowBytes: Int { dots / 8 }

    public static var maximumRows: Int {
        Int(Double(maximumLengthMM) / 25.4 * Double(dpi))
    }
}

public enum Darkness: String, Codable, CaseIterable, Identifiable, Sendable {
    case light = "Light"
    case normal = "Normal"

    public var id: Self { self }
    var densityByte: UInt8 { self == .light ? 0x01 : 0x04 }
    var heatByte: UInt8 { self == .light ? 0x64 : 0x96 }
}

public enum RenderingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case text = "Text"
    case photo = "Photo"

    public var id: Self { self }
}

public enum PhotoDither: String, Codable, CaseIterable, Identifiable, Sendable {
    case floydSteinberg = "Floyd–Steinberg"
    case atkinson = "Atkinson"
    case blueNoise = "Blue noise"

    public var id: Self { self }
}

public enum PhotoTone: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard = "Standard"
    case lifted = "Lifted midtones"
    case calibrated110mm = "Calibrated 110 mm"

    public var id: Self { self }
}

public enum TearOffFeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case short = "Short"
    case standard = "Normal"
    case extra = "Extra"

    public var id: Self { self }
    var repetitions: Int {
        switch self {
        case .short: 1
        case .standard: 2
        case .extra: 3
        }
    }
}

public struct PrintSettings: Codable, Equatable, Sendable {
    public var roll: RollWidth = .wide
    public var darkness: Darkness = .normal
    public var rendering: RenderingMode = .text
    public var photoDither: PhotoDither = .floydSteinberg
    public var photoTone: PhotoTone = .standard
    public var autoContrast = false
    public var localContrast = false
    public var trimTrailingBlank = false
    public var feed: TearOffFeed = .standard

    public var availablePhotoTones: [PhotoTone] {
        roll == .wide && photoDither != .atkinson ? PhotoTone.allCases : [.standard, .lifted]
    }

    public var effectivePhotoTone: PhotoTone {
        availablePhotoTones.contains(photoTone) ? photoTone : .standard
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roll = try values.decode(RollWidth.self, forKey: .roll)
        darkness = try values.decode(Darkness.self, forKey: .darkness)
        rendering = try values.decode(RenderingMode.self, forKey: .rendering)
        photoDither = try values.decodeIfPresent(PhotoDither.self, forKey: .photoDither) ?? .floydSteinberg
        photoTone = try values.decodeIfPresent(PhotoTone.self, forKey: .photoTone) ?? .standard
        autoContrast = try values.decodeIfPresent(Bool.self, forKey: .autoContrast) ?? false
        localContrast = try values.decodeIfPresent(Bool.self, forKey: .localContrast) ?? false
        trimTrailingBlank = try values.decode(Bool.self, forKey: .trimTrailingBlank)
        feed = try values.decode(TearOffFeed.self, forKey: .feed)
    }
}

public struct PrinterSelection: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public struct NearbyPrinter: Identifiable, Equatable, Sendable {
    public let selection: PrinterSelection
    public let signal: Int
    public var id: UUID { selection.id }
}

public struct PrinterConfiguration: Codable, Equatable, Sendable {
    public var printer: PrinterSelection?
    public var settings = PrintSettings()

    public init() {}
}

public struct ConfigurationStore {
    private let defaults: UserDefaults
    private let key = "printerConfiguration"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public static func phone() throws -> ConfigurationStore {
        guard let appGroup = Bundle.main.object(forInfoDictionaryKey: "M04SAppGroup") as? String,
              !appGroup.isEmpty,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) != nil,
              let defaults = UserDefaults(suiteName: appGroup) else {
            throw PrintFailure.sharedSettingsUnavailable
        }
        return ConfigurationStore(defaults: defaults)
    }

    public func load() -> PrinterConfiguration {
        guard let data = defaults.data(forKey: key),
              let configuration = try? JSONDecoder().decode(PrinterConfiguration.self, from: data) else {
            return PrinterConfiguration()
        }
        return configuration
    }

    public func save(_ configuration: PrinterConfiguration) throws {
        defaults.set(try JSONEncoder().encode(configuration), forKey: key)
    }
}

public enum PrintFailure: LocalizedError, Equatable, Sendable {
    case noSelection
    case sharedSettingsUnavailable
    case bluetoothUnavailable
    case bluetoothOff
    case bluetoothPermission
    case busy
    case unavailable
    case incompatible
    case coverOpen
    case paperOut
    case wrongRoll(requested: String, loaded: String)
    case disconnected
    case invalidDocument
    case invalidRaster
    case rollPageTooLong
    case timeout(String)
    case transport(String)
    case uncertain(String)

    public var errorDescription: String? {
        switch self {
        case .noSelection: "Choose your M04S in Settings."
        case .sharedSettingsUnavailable: "The app and Share action need the same App Group in their signing profiles."
        case .bluetoothUnavailable: "Bluetooth is unavailable on this device."
        case .bluetoothOff: "Turn on Bluetooth and try again."
        case .bluetoothPermission: "Allow Bluetooth access in System Settings."
        case .busy: "The printer is busy. Wait for the current job to finish."
        case .unavailable: "The selected M04S is out of range, turned off, or busy on another device."
        case .incompatible: "This device did not provide the M04S print service."
        case .coverOpen: "Close the printer cover before printing."
        case .paperOut: "Load paper and make sure it reaches the output slot."
        case let .wrongRoll(requested, loaded): "This job requests \(requested) paper. Settings show a \(loaded) roll."
        case .disconnected: "The Bluetooth connection to the printer ended."
        case .invalidDocument: "The image or PDF could not be opened."
        case .invalidRaster: "This page does not fit the selected roll."
        case .rollPageTooLong: "This page exceeds the printer's single-page limit of about 5.5 meters."
        case let .timeout(operation): "The printer did not respond while \(operation)."
        case let .transport(message): message
        case let .uncertain(message): "\(message) Check the paper before printing again."
        }
    }
}
