import XCTest
@testable import FamilyTVCore

final class NVAProtocolTests: XCTestCase {
    func testSetupStatusDoesNotRequireReasonPhrase() throws {
        for line in ["NVA/1.0 200 OK", "NVA/1.0 200", "NVA/1.0 200 "] {
            var events: [String] = []
            try NVAProtocol.validateSetup(Array((line + "\r\nSession: secret\r\n\r\n").utf8)) { events.append($0) }
            XCTAssertEqual(events, ["native.receiver.setup.status.200"])
        }
    }
    func testOnlyUnavailableAndConnectionAreRetried() {
        XCTAssertTrue(NVAReadiness.shouldRetry(NativeTVError.connection))
        for code in [401, 403, 404, 500, 503] {
            XCTAssertThrowsError(try NVAProtocol.validateSetup(Array("NVA/1.0 \(code) Error\r\n\r\n".utf8), diagnostic: { _ in })) {
                XCTAssertEqual(NVAReadiness.shouldRetry($0), code == 503)
            }
        }
        XCTAssertFalse(NVAReadiness.shouldRetry(CancellationError()))
        XCTAssertFalse(NVAReadiness.shouldRetry(NativeTVError.protocolFailure))
        for text in ["HTTP/1.1 200 OK\r\n\r\n", "NVA/1.0 abc\r\n\r\n", "NVA/1.0 200", "garbage\r\n\r\n"] {
            XCTAssertThrowsError(try NVAProtocol.validateSetup(Array(text.utf8), diagnostic: { _ in })) {
                XCTAssertFalse(NVAReadiness.shouldRetry($0))
            }
        }
    }
    func testStopFrameHasNoBodyOrSystemCommand() {
        let frame = NVAProtocol.stopFrame(sequence: 9)
        XCTAssertEqual(frame, [0xe0, 2, 0, 0, 0, 9, 1, 7] + Array("Command".utf8) + [4] + Array("Stop".utf8))
        XCTAssertEqual(frame.count, 20)
    }
    func testPlayURLUsesExactMediaAndTitle() throws {
        let url = URL(string: "https://example.com/media.mp4?test=1&part=2")!
        let body = try NVAProtocol.playURLPayload(url: url, title: "示例节目")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["url": url.absoluteString, "title": "示例节目"])
        let frame = try NVAProtocol.playFrame(body, sequence: 42)
        XCTAssertEqual(Array(frame.prefix(6)), [0xe0, 3, 0, 0, 0, 42])
        XCTAssertEqual(String(decoding: frame[8..<15], as: UTF8.self), "Command")
        XCTAssertEqual(String(decoding: frame[16..<23], as: UTF8.self), "PlayUrl")
        XCTAssertEqual(Int(NVAProtocol.value(Array(frame[23..<27]))), body.count)
        XCTAssertEqual(Data(frame.dropFirst(27)), body)
    }
    func testUnsafeOrOversizedPayloadRejected() {
        for value in ["file:///tmp/test", "bilibili://projection", "https://user:password@example.com/movie"] {
            XCTAssertThrowsError(try NVAProtocol.playURLPayload(url: URL(string: value)!, title: "test"))
        }
        XCTAssertThrowsError(try NVAProtocol.playFrame(Data(repeating: 0, count: 32769), sequence: 1))
        XCTAssertThrowsError(try NVAProtocol.playURLPayload(url: URL(string: "https://example.com/a")!, title: String(repeating: "a", count: 4096)))
    }
    func testWordRoundTrip() {
        for value: UInt32 in [0, 1, 255, 65536, UInt32.max] {
            XCTAssertEqual(NVAProtocol.value(NVAProtocol.word(value)), value)
        }
    }
}
