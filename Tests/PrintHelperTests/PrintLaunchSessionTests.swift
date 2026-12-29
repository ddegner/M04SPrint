import Foundation
import Testing
@testable import PrintHelperSupport

private let helperArguments = ["M04S Print", "--m04s-launch-on-print"]

@Test func quitPreferencePersistsAcrossHelperLaunches() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(PrintLaunchSession(arguments: helperArguments, defaults: defaults).isTemporary)
    defaults.set(false, forKey: PrintLaunchSession.quitAfterPrintingKey)
    var session = PrintLaunchSession(arguments: helperArguments, defaults: defaults)
    #expect(session.launchedByHelper)
    #expect(!session.isTemporary)
    let start = ContinuousClock.now
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(30)) == false)

    defaults.set(true, forKey: PrintLaunchSession.quitAfterPrintingKey)
    #expect(PrintLaunchSession(arguments: helperArguments, defaults: defaults).isTemporary)
    #expect(!PrintLaunchSession(arguments: ["M04S Print"], defaults: defaults).isTemporary)
}

@Test func manualAndLoginLaunchesStayOpen() {
    let start = ContinuousClock.now
    for arguments in [["M04S Print"], ["M04S Print", "-psn_0_12345"]] {
        var session = PrintLaunchSession(arguments: arguments)
        #expect(!session.isTemporary)
        #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start) == false)
        #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(30)) == false)
    }
}

@Test func helperWaitsForBothQueuesAndAnIdleInterval() {
    let start = ContinuousClock.now
    var session = PrintLaunchSession(arguments: helperArguments)
    #expect(session.isTemporary)
    // CUPS can spend time retrying before it sends a job to the local IPP service.
    #expect(session.shouldQuit(macQueueIdle: false, printerIdle: true, now: start) == false)
    #expect(session.shouldQuit(macQueueIdle: false, printerIdle: true, now: start + .seconds(30)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: false, now: start + .seconds(60)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(61)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(63)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(64)) == true)
}

@Test(arguments: [true, false])
func newWorkResetsIdleInterval(macQueueBusy: Bool) {
    let start = ContinuousClock.now
    var session = PrintLaunchSession(arguments: helperArguments)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start) == false)
    #expect(session.shouldQuit(macQueueIdle: !macQueueBusy, printerIdle: macQueueBusy, now: start + .seconds(2)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(3)) == false)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(6)) == true)
}

@Test func userOpeningTheAppCancelsAutoQuit() {
    let start = ContinuousClock.now
    var session = PrintLaunchSession(arguments: helperArguments)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start) == false)
    session.keepOpen()
    #expect(session.launchedByHelper)
    #expect(!session.isTemporary)
    #expect(session.shouldQuit(macQueueIdle: true, printerIdle: true, now: start + .seconds(20)) == false)
}
