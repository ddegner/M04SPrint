import Foundation

/// Only the helper may start a temporary session. Opening the app explicitly
/// during that session transfers its lifetime to the user.
struct PrintLaunchSession {
    static let quitAfterPrintingKey = "quitAfterPrinting"
    static let defaultQuitAfterPrinting = true

    let launchedByHelper: Bool
    private(set) var isTemporary: Bool
    private var idleSince: ContinuousClock.Instant?

    init(arguments: [String], quitAfterPrinting: Bool = defaultQuitAfterPrinting) {
        launchedByHelper = arguments.contains("--m04s-launch-on-print")
        isTemporary = launchedByHelper && quitAfterPrinting
    }

    init(arguments: [String], defaults: UserDefaults) {
        let preference = defaults.object(forKey: Self.quitAfterPrintingKey) as? Bool
        self.init(arguments: arguments, quitAfterPrinting: preference ?? Self.defaultQuitAfterPrinting)
    }

    mutating func keepOpen() {
        isTemporary = false
    }

    mutating func shouldQuit(macQueueIdle: Bool, printerIdle: Bool, now: ContinuousClock.Instant) -> Bool {
        guard isTemporary else { return false }
        guard macQueueIdle && printerIdle else {
            idleSince = nil
            return false
        }
        guard let idleSince else {
            self.idleSince = now
            return false
        }
        return now - idleSince >= .seconds(3)
    }
}
