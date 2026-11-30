import Foundation
import XCTest
@testable import FamilyTVCore

private let testIP = "10.23.45.67"

private final class ReceiverStub: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var fault = false
    nonisolated(unsafe) static var foreignControl = false
    nonisolated(unsafe) static var relativeControl = false
    nonisolated(unsafe) static var responseStatus = 200

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let fault = Self.fault
        let foreign = Self.foreignControl
        let relative = Self.relativeControl
        let status = Self.responseStatus
        Self.lock.unlock()
        let action = request.value(forHTTPHeaderField: "SOAPACTION")?
            .split(separator: "#").last.map { String($0).replacingOccurrences(of: "\"", with: "") }
        let body: String
        if let action {
            if fault {
                body = "<s:Envelope xmlns:s='http://schemas.xmlsoap.org/soap/envelope/'><s:Body><s:Fault><detail><UPnPError><errorCode>1</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>"
            } else {
                let info = action == "GetTransportInfo" ? "<CurrentTransportState>STOPPED</CurrentTransportState><CurrentTransportStatus>OK</CurrentTransportStatus><CurrentSpeed>1</CurrentSpeed>" : ""
                body = "<s:Envelope xmlns:s='http://schemas.xmlsoap.org/soap/envelope/'><s:Body><u:\(action)Response xmlns:u='urn:schemas-upnp-org:service:AVTransport:1'>\(info)</u:\(action)Response></s:Body></s:Envelope>"
            }
        } else {
            let path = foreign ? "http://other.invalid/control" : (relative ? "" : "/") + "_urn:schemas-upnp-org:service:AVTransport_control"
            body = "<root><URLBase>http://\(testIP):49152</URLBase><device><serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>\(path)</controlURL></service></serviceList></device></root>"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: action == nil ? 200 : status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func reset(fault: Bool = false, foreign: Bool = false, relative: Bool = false, status: Int = 200) {
        lock.lock(); defer { lock.unlock() }
        requests = []; self.fault = fault; foreignControl = foreign
        relativeControl = relative
        responseStatus = status
    }
    static func snapshot() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }
}

final class LeboTransportTests: XCTestCase {
    func testHTTP500ReportsProtocolFaultWithoutPlayback() async {
        ReceiverStub.reset(fault: true, status: 500)
        do {
            _ = try await controller().transportInfo()
            XCTFail("HTTP 500 must fail")
        } catch DLNAError.httpResponse(let status, let detail) {
            XCTAssertEqual(status, 500)
            XCTAssertTrue(detail.contains("fault=true"))
            XCTAssertTrue(detail.contains("upnp=1"))
        } catch { XCTFail("Unexpected error: \(error)") }
        XCTAssertEqual(ReceiverStub.snapshot().count, 2)
        XCTAssertEqual(ReceiverStub.snapshot().last?.value(forHTTPHeaderField: "SOAPACTION"), "\"urn:schemas-upnp-org:service:AVTransport:1#GetTransportInfo\"")
    }

    func testActualLeboRelativeControlURLWithColons() async throws {
        ReceiverStub.reset(relative: true)
        let info = try await controller().transportInfo()
        XCTAssertEqual(info.state, "STOPPED")
        let requests = ReceiverStub.snapshot()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.url?.absoluteString, "http://\(testIP):49152/_urn:schemas-upnp-org:service:AVTransport_control")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "SOAPACTION"), "\"urn:schemas-upnp-org:service:AVTransport:1#GetTransportInfo\"")
    }

    private func controller() -> DLNAController {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReceiverStub.self]
        return DLNAController(televisionIP: testIP, session: URLSession(configuration: config))
    }

    func testLeboPlayStopAndReadStateUseAdvertisedEndpoint() async throws {
        ReceiverStub.reset()
        let tv = controller()
        try await tv.play(url: URL(string: "https://example.com/movie.mp4?a=1&b=2")!, title: "示例节目")
        try await tv.stop()
        let info = try await tv.transportInfo()
        XCTAssertEqual(info.state, "STOPPED")
        let requests = ReceiverStub.snapshot()
        XCTAssertEqual(requests.first?.url?.absoluteString, "http://\(testIP):49152/description.xml")
        XCTAssertEqual(requests.dropFirst().compactMap { $0.value(forHTTPHeaderField: "SOAPACTION")?.split(separator: "#").last.map(String.init) }, ["SetAVTransportURI\"", "Play\"", "Stop\"", "GetTransportInfo\""])
        XCTAssertTrue(requests.dropFirst().allSatisfy { $0.url?.path == "/_urn:schemas-upnp-org:service:AVTransport_control" })
    }

    func testHTTP200FaultDoesNotSendPlay() async {
        ReceiverStub.reset(fault: true)
        do {
            try await controller().play(url: URL(string: "https://example.com/video.mp4")!, title: "Test")
            XCTFail("SOAP fault must fail")
        } catch {}
        XCTAssertEqual(ReceiverStub.snapshot().count, 2)
    }

    func testCancelledAfterSettingURIDoesNotSendPlay() async {
        ReceiverStub.reset()
        let tv = controller()
        let task = Task {
            do {
                try await tv.play(url: URL(string: "https://example.com/video.mp4")!, title: "Test") { event in
                    if event == "tv.SetAVTransportURI.response 200" {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }
        let cancelled = await task.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(ReceiverStub.snapshot().count, 2)
    }

    func testDescriptionCannotRedirectCommandsToOtherHost() async {
        ReceiverStub.reset(foreign: true)
        do { try await controller().stop(); XCTFail("Foreign control URL must fail") }
        catch {}
        XCTAssertEqual(ReceiverStub.snapshot().count, 1)
    }
}
