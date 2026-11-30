import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ResolveError: Error, LocalizedError, Sendable {
    case invalidResponse
    case apiError(Int)
    case noPlayableStream

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: return "视频服务返回异常"
        case .apiError: return "视频暂时不可用"
        case .noPlayableStream: return "没有找到可播放的视频"
        }
    }
}

public enum ImportError: Error, LocalizedError, Sendable {
    case invalidLink
    case videoUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidLink: return "请粘贴 bilibili.com 或 b23.tv 的视频链接"
        case .videoUnavailable: return "暂时无法读取这个视频，请检查链接后重试"
        }
    }
}

public struct ImportedBilibiliVideo: Equatable, Sendable {
    public let title: String
    public let aid: Int64
    public let cid: Int64
}

public struct BilibiliResolver: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func importVideo(from value: String) async throws -> ImportedBilibiliVideo {
        guard let enteredURL = Self.acceptedURL(value) else { throw ImportError.invalidLink }
        var request = URLRequest(url: enteredURL)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        let (_, response) = try await session.data(for: request)
        guard let finalURL = response.url, let host = finalURL.host?.lowercased(),
              host == "bilibili.com" || host.hasSuffix(".bilibili.com"),
              let bvid = Self.bvid(in: finalURL.absoluteString) else { throw ImportError.invalidLink }

        var components = URLComponents(string: "https://api.bilibili.com/x/web-interface/view")!
        components.queryItems = [URLQueryItem(name: "bvid", value: bvid)]
        var metadataRequest = URLRequest(url: components.url!)
        metadataRequest.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        metadataRequest.timeoutInterval = 12
        let (data, metadataResponse) = try await session.data(for: metadataRequest)
        guard (metadataResponse as? HTTPURLResponse)?.statusCode == 200,
              let payload = try? JSONDecoder().decode(VideoViewResponse.self, from: data),
              payload.code == 0, let video = payload.data, let page = video.pages.first else {
            throw ImportError.videoUnavailable
        }
        return ImportedBilibiliVideo(title: video.title, aid: video.aid, cid: page.cid)
    }

    public static func acceptedURL(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              host == "b23.tv" || host.hasSuffix(".b23.tv") ||
                host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { return nil }
        return url
    }

    public static func bvid(in value: String) -> String? {
        guard let range = value.range(of: #"BV[0-9A-Za-z]{10}"#, options: .regularExpression) else { return nil }
        return String(value[range])
    }

    public func resolve(_ item: ContentItem) async throws -> URL {
        guard item.provider == .bilibili, item.status == .ready else {
            throw ResolveError.noPlayableStream
        }
        return try await playableURL(for: item)
    }

    /// Resolves a family-managed item only for an explicit on-site test.
    public func resolveForTesting(_ item: ContentItem) async throws -> URL {
        guard item.provider == .bilibili,
              item.status == .draft || item.status == .techVerified else {
            throw ResolveError.noPlayableStream
        }
        return try await playableURL(for: item)
    }

    private func playableURL(for item: ContentItem) async throws -> URL {
        var components = URLComponents(string: "https://api.bilibili.com/x/player/playurl")!
        components.queryItems = [
            URLQueryItem(name: "avid", value: String(item.aid)),
            URLQueryItem(name: "cid", value: String(item.cid)),
            URLQueryItem(name: "qn", value: "32"),
            URLQueryItem(name: "fnval", value: "0"),
            URLQueryItem(name: "fourk", value: "0"),
            URLQueryItem(name: "platform", value: "html5"),
            URLQueryItem(name: "high_quality", value: "1"),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ResolveError.invalidResponse
        }
        let payload = try JSONDecoder().decode(PlayURLResponse.self, from: data)
        guard payload.code == 0 else { throw ResolveError.apiError(payload.code) }
        guard let value = payload.data?.durl.first?.url, let url = URL(string: value) else {
            throw ResolveError.noPlayableStream
        }
        return url
    }
}

private struct VideoViewResponse: Decodable {
    let code: Int
    let data: VideoViewData?
}

private struct VideoViewData: Decodable {
    let title: String
    let aid: Int64
    let pages: [VideoViewPage]
}

private struct VideoViewPage: Decodable { let cid: Int64 }

private struct PlayURLResponse: Decodable {
    let code: Int
    let data: PlayURLData?
}

private struct PlayURLData: Decodable {
    let durl: [PlayURLStream]
}

private struct PlayURLStream: Decodable {
    let url: String
}
