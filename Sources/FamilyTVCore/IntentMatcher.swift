import Foundation

public enum MatchResult: Equatable, Sendable {
    case matched(ContentItem)
    case notFound
    case ambiguous
}

public struct IntentMatcher: Sendable {
    public init() {}

    public func match(_ transcript: String, in library: [ContentItem]) -> MatchResult {
        let request = normalize(transcript)
        guard !request.isEmpty else { return .notFound }

        let readyItems = library.filter { $0.status == .ready }
        let matches = readyItems.filter { item in
            ([item.title] + item.aliases).contains { alias in
                let candidate = normalize(alias)
                return request == candidate || request.contains(candidate)
            }
        }

        if matches.count == 1, let item = matches.first {
            return .matched(item)
        }
        return matches.isEmpty ? .notFound : .ambiguous
    }

    public func normalize(_ value: String) -> String {
        let removablePrefixes = ["请给我", "麻烦", "我想要", "我想", "我要", "帮我", "给我"]
        var result = value
            .lowercased()
            .replacingOccurrences(of: "播放", with: "")
            .replacingOccurrences(of: "放一下", with: "")
            .replacingOccurrences(of: "放", with: "")
            .replacingOccurrences(of: "看一下", with: "")
            .replacingOccurrences(of: "看", with: "")

        for prefix in removablePrefixes where result.hasPrefix(prefix) {
            result.removeFirst(prefix.count)
        }

        return result.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }
}
