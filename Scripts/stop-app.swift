import AppKit
import Foundation
import Darwin
let identifier = CommandLine.arguments[1]
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
// NSRunningApplication.isTerminated can remain stale in this command-line run loop.
// Wait for the original processes themselves to exit before replacing their bundle.
let processIDs = apps.map(\.processIdentifier)
func isAlive(_ pid: pid_t) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) == 0 { return true }
    return errno != ESRCH
}
for app in apps { _ = app.terminate() }
let deadline = Date().addingTimeInterval(12)
while processIDs.contains(where: isAlive), Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
if processIDs.contains(where: isAlive) {
    fputs("Application did not finish quitting; installation stopped.\n", stderr)
    exit(1)
}
