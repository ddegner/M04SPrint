import Foundation

/// The original standalone helper and the in-app installer share one per-user job.
actor PrintHelper {
    enum State { case absent, disabled, enabled, needsAttention }

    private static let label = "local.phomemo.m04s.launch-on-print"
    private static let name = "M04SLaunchOnPrint"
    private let domain = "gui/\(getuid())"
    private var service: String { "\(domain)/\(Self.label)" }

    private let app: URL
    private let address: String
    private let executable: URL
    private let agent: URL
    private let parkedAgent: URL
    private let launchctl: @Sendable ([String]) throws -> Int32
    private let files = FileManager.default

    init(app: URL = Bundle.main.bundleURL, address: String,
         library: URL = URL.libraryDirectory,
         launchctl: @escaping @Sendable ([String]) throws -> Int32 = { try PrintHelper.runLaunchctl($0) }) {
        self.app = app
        self.address = address
        self.launchctl = launchctl
        let support = library.appending(path: "Application Support/M04S Print", directoryHint: .isDirectory)
        executable = support.appending(path: Self.name)
        agent = library.appending(path: "LaunchAgents/\(Self.label).plist")
        // Earlier instructions disabled the helper by moving the plist here.
        parkedAgent = support.appending(path: "\(Self.label).plist")
    }

    func state() throws -> State {
        let loaded = try isLoaded()
        let configured = try ownsAgent(at: agent)
        let installed = try isRegularFile(executable)
        if loaded || configured {
            return loaded && configured && installed && files.isExecutableFile(atPath: executable.path)
                ? .enabled : .needsAttention
        }
        let parked = try ownsAgent(at: parkedAgent)
        return installed || parked ? .disabled : .absent
    }

    func enable() throws {
        if try state() == .enabled { return }
        let bundled = app.appending(path: "Contents/Helpers/\(Self.name)")
        let binary = try Data(contentsOf: bundled)
        let configuration: [String: Any] = [
            "Label": Self.label,
            "LimitLoadToSessionType": "Aqua",
            "KeepAlive": true,
            "ProgramArguments": [executable.path, app.path, address]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: configuration, format: .xml, options: 0)
        try disable()
        for folder in [executable.deletingLastPathComponent(), agent.deletingLastPathComponent()] {
            try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        }
        try binary.write(to: executable, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try data.write(to: agent, options: .atomic)
        do {
            guard try launchctl(["bootstrap", domain, agent.path]) == 0, try isLoaded() else {
                throw HelperError.start
            }
        } catch {
            // A failed opt-in must not silently enable the agent on the next login.
            try disable()
            throw error
        }
    }

    func disable() throws {
        let configured = try ownsAgent(at: agent)
        let parked = try ownsAgent(at: parkedAgent)
        if try isLoaded() {
            guard try launchctl(["bootout", service]) == 0 else { throw HelperError.stop }
        }
        if configured { try files.removeItem(at: agent) }
        if parked { try files.removeItem(at: parkedAgent) }
    }

    func remove() throws {
        let installed = try isRegularFile(executable)
        try disable()
        if installed { try files.removeItem(at: executable) }
    }

    private func isRegularFile(_ url: URL) throws -> Bool {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try files.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw HelperError.conflict }
        return true
    }

    private func ownsAgent(at url: URL) throws -> Bool {
        guard try isRegularFile(url) else { return false }
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["Label"] as? String == Self.label,
              (plist["ProgramArguments"] as? [String])?.first == executable.path else {
            throw HelperError.conflict
        }
        return true
    }

    private func isLoaded() throws -> Bool {
        switch try launchctl(["print", service]) {
        case 0: true
        case 113: false // launchctl's "Could not find service" in this GUI session.
        default: throw HelperError.inspect
        }
    }

    private static func runLaunchctl(_ arguments: [String]) throws -> Int32 {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        command.arguments = arguments
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        return command.terminationStatus
    }

    private enum HelperError: LocalizedError {
        case start, stop, inspect, conflict
        var errorDescription: String? {
            switch self {
            case .start: "Couldn’t start the helper. Check M04SLaunchOnPrint in System Settings → General → Login Items."
            case .stop: "Couldn’t stop the print helper. Try again before removing it."
            case .inspect: "Couldn’t check the print helper’s status. Reopen Printer Settings to try again."
            case .conflict: "An unexpected file is in the helper’s installation folder. It was left untouched."
            }
        }
    }
}
