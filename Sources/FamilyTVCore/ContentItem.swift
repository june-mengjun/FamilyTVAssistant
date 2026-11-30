import Foundation

public enum TelevisionAddress {
    /// Only explicitly entered private IPv4 addresses are accepted by family settings.
    public static func normalized(_ input: String) -> String? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let number = Int(part), (0...255).contains(number) else { return nil }
            numbers.append(number)
        }
        guard numbers[0] == 10 || (numbers[0] == 172 && (16...31).contains(numbers[1])) ||
                (numbers[0] == 192 && numbers[1] == 168) else { return nil }
        return numbers.map(String.init).joined(separator: ".")
    }
}

public enum ResourceStatus: String, Codable, Sendable {
    case draft = "DRAFT"
    case techVerified = "TECH_VERIFIED"
    case ready = "READY"
    case broken = "BROKEN"
    case disabled = "DISABLED"
}

public enum ContentProvider: String, Codable, Sendable {
    case bilibili
}

public struct ContentItem: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let aliases: [String]
    public let provider: ContentProvider
    public let aid: Int64
    public let cid: Int64
    public let status: ResourceStatus

    public init(
        id: UUID = UUID(),
        title: String,
        aliases: [String],
        provider: ContentProvider,
        aid: Int64,
        cid: Int64,
        status: ResourceStatus
    ) {
        self.id = id
        self.title = title
        self.aliases = aliases
        self.provider = provider
        self.aid = aid
        self.cid = cid
        self.status = status
    }
}

public enum FamilyLibrary {
    public static let initial: [ContentItem] = []
}
