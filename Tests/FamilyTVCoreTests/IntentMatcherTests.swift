import XCTest
@testable import FamilyTVCore

final class IntentMatcherTests: XCTestCase {
    private let matcher = IntentMatcher()
    private let sample = [ContentItem(title: "示例节目", aliases: ["示例节目"], provider: .bilibili, aid: 1, cid: 2, status: .ready)]

    func testMatchesReadyAlias() {
        let result = matcher.match("我想看《示例节目》", in: sample)
        guard case let .matched(item) = result else {
            return XCTFail("应该唯一命中示例节目")
        }
        XCTAssertEqual(item.title, "示例节目")
    }

    func testUnknownRequestNeverFallsBackToRecommendation() {
        XCTAssertEqual(matcher.match("我想看新闻", in: sample), .notFound)
    }

    func testNonReadyContentCannotMatch() {
        let draft = ContentItem(
            title: "测试片",
            aliases: ["测试片"],
            provider: .bilibili,
            aid: 1,
            cid: 2,
            status: .draft
        )
        XCTAssertEqual(matcher.match("播放测试片", in: [draft]), .notFound)
    }

    func testAmbiguousAliasesDoNotAutoplay() {
        let first = ContentItem(
            title: "戏曲一",
            aliases: ["戏曲"],
            provider: .bilibili,
            aid: 1,
            cid: 1,
            status: .ready
        )
        let second = ContentItem(
            title: "戏曲二",
            aliases: ["戏曲"],
            provider: .bilibili,
            aid: 2,
            cid: 2,
            status: .ready
        )
        XCTAssertEqual(matcher.match("看戏曲", in: [first, second]), .ambiguous)
    }
}
