import Observation
import ServiceManagement

@MainActor
@Observable
final class LaunchSettings {
    private let helper = PrintHelper(address: MacPrintService.address)
    private var loginStatus = SMAppService.mainApp.status
    private var loginError: String?
    private(set) var helperState: PrintHelper.State?
    private(set) var helperError: String?
    private(set) var busy = false

    var launchAtLogin: Bool {
        get { loginStatus == .enabled }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                loginError = nil
            } catch {
                loginError = error.localizedDescription
            }
            loginStatus = SMAppService.mainApp.status
        }
    }

    var loginMessage: String? {
        if loginStatus == .requiresApproval {
            return "Enable M04S Print in Login Items to start it automatically."
        }
        return loginError
    }

    var launchWhenPrinting: Bool {
        get { helperState == .enabled }
        set {
            changeHelper { helper in
                if newValue {
                    try await helper.enable()
                } else {
                    try await helper.disable()
                }
            }
        }
    }

    func removeHelper() {
        changeHelper { try await $0.remove() }
    }

    func refresh() {
        loginStatus = SMAppService.mainApp.status
        changeHelper { _ in }
    }

    private func changeHelper(_ action: @escaping (PrintHelper) async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action(helper)
                helperError = nil
            } catch {
                helperError = error.localizedDescription
            }
            do {
                helperState = try await helper.state()
            } catch {
                helperState = nil
                helperError = error.localizedDescription
            }
        }
    }
}
