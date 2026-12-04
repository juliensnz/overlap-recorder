import CoreGraphics
import Foundation

/// The sync code the cockpit draws on the Mac's screen during a free flight (docs/mac-cockpit-plan.md, phase 2) and a
/// race's start (phase 3): the same compact Aztec the phone shows (`SyncCode`, `SyncQR`), ticking every quarter second
/// from the code's zero.
public enum CockpitCode {
    /// Seconds between two values
    public static let step = SyncCode.step

    /// A new random 4-digit code (a free flight started on the Mac)
    public static func newCode() -> String { SyncCode.newCode() }

    /// The code `code` shows at `date` for a code whose clock read 0 at `start`
    public static func image(code: String, at date: Date, since start: Date) -> CGImage? {
        SyncQR.cgImage(SyncCode.payload(code: code, tick: SyncCode.tick(at: date, since: start)))
    }
}
