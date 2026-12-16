import Foundation
@testable import Reed

/// A settable clock for `ClipboardRestorer` tests. Checks are judged when
/// they run, so `onTime` wraps a recorded check to move the clock to its
/// scheduled time first: an on-time timer, run in whatever order a test
/// chooses.
final class ClipboardTestClock {
    var now: TimeInterval = 0

    func restorer() -> ClipboardRestorer { ClipboardRestorer(clock: { [unowned self] in now }) }

    func onTime(_ delay: TimeInterval, _ check: @escaping () -> Void) -> () -> Void {
        let start = now
        return { [unowned self] in
            now = start + delay
            check()
        }
    }
}
