// MenubarIconRecovery — recovers the status item if it was removed by the system.

import AppKit

final class MenubarIconRecovery {
    static func restore(completion: @escaping () -> Void) {
        // Request StatusKit approval if needed
        // The status item will be recreated by the caller
        completion()
    }
}
