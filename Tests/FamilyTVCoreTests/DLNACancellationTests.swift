import XCTest
@testable import FamilyTVCore

final class DLNACancellationTests: XCTestCase {
    func testPrivateTelevisionAddresses() {
        XCTAssertEqual(TelevisionAddress.normalized(" 192.168.042.10\n"), "192.168.42.10")
        XCTAssertEqual(TelevisionAddress.normalized("10.0.0.2"), "10.0.0.2")
        XCTAssertEqual(TelevisionAddress.normalized("172.16.0.2"), "172.16.0.2")
        XCTAssertEqual(TelevisionAddress.normalized("172.31.0.2"), "172.31.0.2")
    }

    func testRejectsInvalidAndNonPrivateAddresses() {
        for address in ["", "localhost", "127.0.0.1", "8.8.8.8", "172.15.0.2", "172.32.0.2",
                        "192.168.1.256", "192.168.1", "192.168..1", "192.168.1.2:9958",
                        "http://192.168.1.2", "192.168.-1.2", "192.168.1.2/path"] {
            XCTAssertNil(TelevisionAddress.normalized(address), address)
        }
    }

    func testAcceptsOnlyBilibiliHTTPSLinks() {
        XCTAssertNotNil(BilibiliResolver.acceptedURL("https://b23.tv/mock-link"))
        XCTAssertNotNil(BilibiliResolver.acceptedURL("https://www.bilibili.com/video/BV0000000000"))
        XCTAssertNil(BilibiliResolver.acceptedURL("http://b23.tv/mock-link"))
        XCTAssertNil(BilibiliResolver.acceptedURL("https://b23.tv.evil.example/video"))
    }

    func testExtractsBVID() {
        XCTAssertEqual(BilibiliResolver.bvid(in: "https://www.bilibili.com/video/BV0000000000?p=1"), "BV0000000000")
        XCTAssertNil(BilibiliResolver.bvid(in: "https://www.bilibili.com/video/not-a-video"))
    }

    func testNormalResolverRejectsDraftBeforeNetworking() async {
        let draft = ContentItem(title: "待测试", aliases: ["待测试"], provider: .bilibili,
                                aid: 1, cid: 2, status: .draft)
        do {
            _ = try await BilibiliResolver().resolve(draft)
            XCTFail("Draft content must never resolve through normal playback")
        } catch let error as ResolveError {
            guard case .noPlayableStream = error else { return XCTFail("Unexpected error: \(error)") }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancelledPlayDoesNotStartNetworkRequest() async {
        let operation = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            let controller = DLNAController(televisionIP: "invalid.invalid")
            do {
                try await controller.play(url: URL(string: "https://example.com/video.mp4")!, title: "Test")
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        let cancelled = await operation.value
        XCTAssertTrue(cancelled)
    }
}
