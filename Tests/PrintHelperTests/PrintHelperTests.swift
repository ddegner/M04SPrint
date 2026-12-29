import Foundation
import Testing
@testable import PrintHelperSupport

// Exercise file operations under a temporary library. Never touch the user's launchd session.
private final class Fixture: Sendable {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let label = "local.phomemo.m04s.launch-on-print"
    let address = "ipp://127.0.0.1:8631/ipp/print"
    var app: URL { root.appending(path: "Test App.app") }
    var library: URL { root.appending(path: "Library") }
    var support: URL { library.appending(path: "Application Support/M04S Print") }
    var executable: URL { support.appending(path: "M04SLaunchOnPrint") }
    var agent: URL { library.appending(path: "LaunchAgents/\(label).plist") }
    var parked: URL { support.appending(path: "\(label).plist") }
    var loaded: URL { root.appending(path: "loaded") }
    private var files: FileManager { .default }

    init() throws {
        let helpers = app.appending(path: "Contents/Helpers")
        try files.createDirectory(at: helpers, withIntermediateDirectories: true)
        try Data("tool".utf8).write(to: helpers.appending(path: executable.lastPathComponent))
    }

    deinit { try? files.removeItem(at: root) }

    func helper(failing command: String? = nil) -> PrintHelper {
        PrintHelper(app: app, address: address, library: library) { [self] args in
            if args.first == command { return 1 }
            let domain = "gui/\(getuid())"
            let service = "\(domain)/\(label)"
            switch args {
            case ["print", service]: return files.fileExists(atPath: loaded.path) ? 0 : 113
            case ["bootstrap", domain, agent.path]:
                try Data().write(to: loaded)
                return 0
            case ["bootout", service]:
                try files.removeItem(at: loaded)
                return 0
            default:
                Issue.record("Unexpected launchctl request \(args)")
                return 1
            }
        }
    }
}

@Test func installDisableReenableAndRemove() async throws {
    let f = try Fixture()
    let helper = f.helper()
    #expect(try await helper.state() == .absent)
    #expect(!FileManager.default.fileExists(atPath: f.agent.path))
    try await helper.enable()
    #expect(try await helper.state() == .enabled)
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: f.agent), format: nil) as? [String: Any]
    #expect(plist?["ProgramArguments"] as? [String] == [f.executable.path, f.app.path, f.address])
    #expect(plist?["KeepAlive"] as? Bool == true)
    try await helper.disable()
    #expect(try await helper.state() == .disabled)
    #expect(!FileManager.default.fileExists(atPath: f.agent.path))
    #expect(FileManager.default.isExecutableFile(atPath: f.executable.path))
    try await helper.enable()
    #expect(try await helper.state() == .enabled)
    try await helper.remove()
    #expect(try await helper.state() == .absent)
    try await helper.remove()
}

@Test(arguments: [false, true])
func removeStandaloneHelperWithoutTouchingPrintFiles(parked: Bool) async throws {
    let f = try Fixture()
    let helper = f.helper()
    try await helper.enable()
    let old = ["Label": f.label, "ProgramArguments": [f.executable.path]] as [String: Any]
    let plist = try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0)
    try plist.write(to: f.agent)
    let log = f.support.appending(path: "IPP.log")
    try Data("keep".utf8).write(to: log)
    if parked {
        try FileManager.default.moveItem(at: f.agent, to: f.parked)
        try FileManager.default.removeItem(at: f.loaded)
    }
    #expect(try await helper.state() == (parked ? .disabled : .enabled))
    try await helper.remove()
    #expect(try await helper.state() == .absent)
    #expect(try Data(contentsOf: log) == Data("keep".utf8))
}

@Test func failedStartDoesNotEnableAtNextLogin() async throws {
    let f = try Fixture()
    let helper = f.helper(failing: "bootstrap")
    await #expect(throws: (any Error).self) { try await helper.enable() }
    #expect(try await helper.state() == .disabled)
    #expect(!FileManager.default.fileExists(atPath: f.agent.path))
    try await helper.remove()
    #expect(try await helper.state() == .absent)
}

@Test func failedStopLeavesWorkingInstallationIntact() async throws {
    let f = try Fixture()
    let helper = f.helper(failing: "bootout")
    try await helper.enable()
    await #expect(throws: (any Error).self) { try await helper.remove() }
    #expect(try await helper.state() == .enabled)
}

@Test func unexpectedAgentIsLeftAlone() async throws {
    let f = try Fixture()
    let helper = f.helper()
    try await helper.enable()
    let unrelated = try PropertyListSerialization.data(fromPropertyList: ["Label": "different"], format: .xml, options: 0)
    try unrelated.write(to: f.agent)
    await #expect(throws: (any Error).self) { try await helper.remove() }
    #expect(try Data(contentsOf: f.agent) == unrelated)
    #expect(FileManager.default.fileExists(atPath: f.loaded.path))
}
