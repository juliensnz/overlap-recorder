import XCTest
@testable import RecorderCore

final class FrameStreamTests: XCTestCase {
    func frame(_ w: Int, _ h: Int, seq: UInt32, t: Double, fill: UInt8) -> Data {
        FrameStream.header(width: w, height: h, seq: seq, time: t) + Data(repeating: fill, count: w * h * 4)
    }

    func testSplitsFramesArrivingInOddChunks() throws {
        let bytes = frame(720, 480, seq: 7, t: 1234.5, fill: 1) + frame(720, 576, seq: 9, t: 1234.6, fill: 2)
        var s = FrameStream()
        var out: [KpFrame] = []
        var i = 0
        let chunk = 65_521  // a prime, so chunk edges fall everywhere, headers included
        while i < bytes.count {
            out += try s.push(bytes.subdata(in: i..<min(i + chunk, bytes.count)))
            i += chunk
        }
        XCTAssertEqual(out.count, 2)
        XCTAssertEqual(out[0].width, 720); XCTAssertEqual(out[0].height, 480); XCTAssertEqual(out[0].seq, 7)
        XCTAssertEqual(out[0].time, 1234.5, accuracy: 1e-6)
        XCTAssertEqual(out[1].height, 576, "PAL size read from the header")
        XCTAssertEqual(out[1].rgb0.count, 720 * 576 * 4)
        XCTAssertEqual(out[1].rgb0.first, 2)
    }

    func testRawFramesWithoutHeaderAreRejected() {
        var s = FrameStream()
        XCTAssertThrowsError(try s.push(Data(repeating: 0, count: 100)))
    }

    func testStatusLine() throws {
        // as Radio::status_json prints it
        let line = #"{"open":true,"usb3":true,"chip":"RTL8822B","rx_state":"streaming","rx_error":"","last_fault":"","mode":"watch","freq_hz":5917000000,"watch_hz":5917000000,"fs":20000000,"banks":1200,"dropped":0,"decode_dropped":0,"restarts":3,"dsp_load":0.4,"decode_load":0.3,"watch_msps":20,"fallback":false,"snr_db":23.5,"video":{"locked":true,"lock":0.95,"std":"NTSC","fps":59.9,"acquisitions":1,"losses":0,"rephases":0,"colour":true},"test":null,"pilots":[]}"#
        let s = try XCTUnwrap(KpStatus.parse(line))
        XCTAssertTrue(s.usb3); XCTAssertTrue(s.streaming); XCTAssertTrue(s.video.locked)
        XCTAssertEqual(s.snrDb, 23.5); XCTAssertEqual(s.video.std, "NTSC"); XCTAssertEqual(s.restarts, 3)
        XCTAssertNil(KpStatus.parse("[info] radio: RTL8822B, USB 2, fastest continuous rate 5.0 MS/s"))
    }

    func testLogLines() {
        let loc = KpLog.adapterLocation("[2026-11-23 21:00:01] [info] USB adapter 0-1 locked for exclusive access")
        XCTAssertEqual(loc?.bus, 0); XCTAssertEqual(loc?.port, 1)
        XCTAssertTrue(KpLog.adapterInUse("[error] USB adapter in use — refusing to open (flock)"))
    }

    func testRaceband() {
        XCTAssertEqual(Raceband.parse("R8"), 5917)
        XCTAssertEqual(Raceband.parse("r1"), 5658)
        XCTAssertEqual(Raceband.parse("5806"), 5806)
        XCTAssertNil(Raceband.parse("R9"))
        XCTAssertEqual(Raceband.name(5917), "R8")
    }
}
