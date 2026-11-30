import XCTest
@testable import FamilyTVCore

final class NativeTVTests: XCTestCase {
    private let testIP = "10.23.45.67"

    func testFixedLaunchAndReadOnlyEndpoints() throws {
        let read = try LetvAppLauncher.makeRequest(ip: testIP, launch: false)
        let launch = try LetvAppLauncher.makeRequest(ip: testIP, launch: true)
        XCTAssertEqual(read.url?.absoluteString, "http://\(testIP):4004/GetAppList")
        XCTAssertEqual(launch.url?.absoluteString, "http://\(testIP):4004/StartApp?pkg=com.xiaodianshi.tv.yst")
        XCTAssertEqual(launch.httpMethod, "GET")
        XCTAssertThrowsError(try LetvAppLauncher.makeRequest(ip: "example.com", launch: true))
        XCTAssertThrowsError(try LetvAppLauncher.makeRequest(ip: "8.8.8.8", launch: true))
    }
    func testApplicationListRequiresExactTarget() throws {
        try LetvAppLauncher.validateApplicationList(Data("[{\"pkgname\":\"com.xiaodianshi.tv.yst\"}]".utf8))
        for text in ["[]", "{}", "not json", "[{\"pkgname\":\"com.xiaodianshi.tv.yst.fake\"}]"] {
            XCTAssertThrowsError(try LetvAppLauncher.validateApplicationList(Data(text.utf8)))
        }
        XCTAssertThrowsError(try LetvAppLauncher.validateApplicationList(Data(repeating: 32, count: 262145)))
    }
    func testInvalidIDsRejected() async {
        let item = ContentItem(title: "test", aliases: [], provider: .bilibili, aid: 0, cid: 1, status: .ready)
        do {
            try await NativeTVController(televisionIP: testIP).play(item)
            XCTFail("Must reject IDs before network")
        } catch NativeTVError.invalidVideo {} catch { XCTFail("Unexpected error") }
    }
    func testPublicAddressRejectedWithoutNetwork() async {
        do {
            try await NativeTVController(televisionIP: "8.8.8.8").check()
            XCTFail("Must reject non-private address")
        } catch NativeTVError.connection {} catch { XCTFail("Unexpected error") }
    }
    func testDisabledContentCannotBePlayedEvenInTestMode() async {
        let item = ContentItem(title: "test", aliases: [], provider: .bilibili, aid: 1, cid: 1, status: .disabled)
        do {
            try await NativeTVController(televisionIP: testIP).play(item, testing: true)
            XCTFail("Must reject disabled content before network")
        } catch NativeTVError.invalidVideo {} catch { XCTFail("Unexpected error") }
    }
    func testDraftCannotBeVoicePlayed() async {
        let item = ContentItem(title: "test", aliases: [], provider: .bilibili, aid: 1, cid: 1, status: .draft)
        do {
            try await NativeTVController(televisionIP: testIP).play(item)
            XCTFail("Must reject draft before network")
        } catch NativeTVError.invalidVideo {} catch { XCTFail("Unexpected error") }
    }
}
