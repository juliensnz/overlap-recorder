import Foundation
import Testing
@testable import RecorderCore

struct CockpitCodeTests {
    @Test func theMacsFlightCodeReadsBackWithItsClock() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let img = try #require(CockpitCode.image(code: "7302", at: start.addingTimeInterval(12.3), since: start))
        #expect(img.width == img.height)
        // 12.3 s is the 49th quarter second: "7302" + "0049"
        #expect(SyncCode.parse("73020049") == SyncCode.Payload(code: "7302", tick: 49))
        #expect(SyncCode.payload(code: "7302", tick: SyncCode.tick(at: start.addingTimeInterval(12.3), since: start)) == "73020049")
    }
}
