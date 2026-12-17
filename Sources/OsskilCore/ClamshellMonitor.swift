import Foundation
import IOKit

/// Queries macOS IOPMrootDomain directly via IOKit to detect clamshell (closed lid) mode,
/// replacing the `ioreg` subprocess call from dictate.lua.
public enum ClamshellMonitor {
    public static func isLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }

        guard let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return false
        }

        return (prop as? Bool) == true
    }
}
