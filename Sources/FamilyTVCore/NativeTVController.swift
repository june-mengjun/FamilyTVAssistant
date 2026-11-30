import Foundation
import Darwin

public enum NativeTVError: Error, LocalizedError {
    case connection, authentication, protocolFailure, commandFailure, invalidVideo
    public var errorDescription: String? {
        switch self {
        case .connection: return "无法连接电视；请检查电视地址、同一 Wi-Fi 和电视是否开机"
        case .authentication: return "电视要求 ADB 认证；此测试版不支持，请勿关闭电视安全认证"
        case .protocolFailure: return "电视控制服务返回异常"
        case .commandFailure: return "电视未确认操作成功，请查看电视画面"
        case .invalidVideo: return "节目编号无效或节目未启用"
        }
    }
}

/// Experimental, private-LAN only. No generic shell API, RSA key import, or auth bypass.
public struct NativeTVController: Sendable {
    public let televisionIP: String
    public init(televisionIP: String) { self.televisionIP = televisionIP }

    public func check() async throws {
        let data = try await LetvAppLauncher.request(ip: televisionIP, launch: false)
        try LetvAppLauncher.validateApplicationList(data)
    }

    public func play(_ item: ContentItem, testing: Bool = false,
                     diagnostic: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        guard item.provider == .bilibili, item.aid > 0, item.cid > 0,
              item.status == .ready || (testing && [.draft, .techVerified].contains(item.status)) else {
            throw NativeTVError.invalidVideo
        }
        guard let ip = TelevisionAddress.normalized(televisionIP) else { throw NativeTVError.connection }
        try Task.checkCancellation()
        // Resolve afresh; never persist signed media URLs or send BV page URLs.
        let resolver = BilibiliResolver()
        diagnostic("native.resolve.start")
        let url = try await (item.status == .ready ? resolver.resolve(item) : resolver.resolveForTesting(item))
        diagnostic("native.resolve.complete")
        let payload = try NVAProtocol.playURLPayload(url: url, title: item.title)
        try Task.checkCancellation()
        diagnostic("native.home.start")
        // Verify the saved television exposes the expected app before launch.
        // No ADB fallback, shell command, or automatic launch retry.
        try await check()
        _ = try await LetvAppLauncher.request(ip: ip, launch: true)
        diagnostic("native.home.accepted")
        // Retry only the connection while the receiver starts. Once any PlayUrl
        // is sent, failure is ambiguous and must not automatically replay it.
        let worker = Task.detached {
            var connected: NVASession?
            let readyDeadline = ProcessInfo.processInfo.systemUptime + 45
            for attempt in 0..<45 {
                try Task.checkCancellation()
                guard ProcessInfo.processInfo.systemUptime < readyDeadline else {
                    diagnostic("native.receiver.prepare.deadline")
                    throw NativeTVError.connection
                }
                diagnostic("native.receiver.prepare.\(attempt + 1)")
                do {
                    let candidate = try NVASession(ip: ip, readyDeadline: readyDeadline)
                    diagnostic("native.receiver.tcp.connected")
                    try candidate.prepare(diagnostic: diagnostic)
                    connected = candidate
                    break
                }
                catch {
                    try Task.checkCancellation()
                    guard NVAReadiness.shouldRetry(error) else {
                        diagnostic("native.receiver.prepare.nonRetryable")
                        throw error
                    }
                    diagnostic("native.receiver.prepare.transientFailure")
                    let remaining = readyDeadline - ProcessInfo.processInfo.systemUptime
                    guard attempt < 44, remaining > 0 else {
                        diagnostic("native.receiver.prepare.deadline")
                        throw NativeTVError.connection
                    }
                    try await Task.sleep(nanoseconds: UInt64(min(1, remaining) * 1_000_000_000))
                }
            }
            guard let connected else { throw NativeTVError.connection }
            diagnostic("native.receiver.ready")
            diagnostic("native.playurl.send")
            try connected.play(payload)
            diagnostic("native.playurl.ack")
        }
        try await withTaskCancellationHandler {
            try await worker.value
            try Task.checkCancellation()
        } onCancel: { worker.cancel() }
    }

    /// Ask the receiver to stop its projection session; never force-stop the
    /// process or launch the app just to stop. ACK is not audiovisual proof.
    public func stop() async throws {
        guard let ip = TelevisionAddress.normalized(televisionIP) else { throw NativeTVError.connection }
        let worker = Task.detached { try NVASession(ip: ip).stop() }
        try await withTaskCancellationHandler {
            try await worker.value
            try Task.checkCancellation()
        } onCancel: { worker.cancel() }
    }

}

enum NVAReadiness {
    // Only before PlayUrl, on a fresh socket. Authentication, unknown statuses
    // and malformed replies must not be hidden by blanket protocol retries.
    static func shouldRetry(_ error: Error) -> Bool {
        if case NativeTVError.connection = error { return true }
        if case NVASetupError.unavailable = error { return true }
        return false
    }
}

/// Fixed, private-LAN endpoints observed on this television. A launch HTTP 200
/// is not playback proof; the caller must still wait for NVA and send PlayUrl.
enum LetvAppLauncher {
    static func makeRequest(ip: String, launch: Bool) throws -> URLRequest {
        guard let ip = TelevisionAddress.normalized(ip),
              let url = URL(string: "http://\(ip):4004/" + (launch ? "StartApp?pkg=com.xiaodianshi.tv.yst" : "GetAppList")) else {
            throw NativeTVError.connection
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue("FamilyTVAssistant", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func validateApplicationList(_ data: Data) throws {
        struct App: Decodable { let pkgname: String }
        guard data.count <= 262144,
              let apps = try? JSONDecoder().decode([App].self, from: data),
              apps.contains(where: { $0.pkgname == "com.xiaodianshi.tv.yst" }) else {
            throw NativeTVError.protocolFailure
        }
    }

    static func request(ip: String, launch: Bool) async throws -> Data {
        let request = try makeRequest(ip: ip, launch: launch)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url else { throw NativeTVError.protocolFailure }
        var data = Data()
        let limit = launch ? 4096 : 262144
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw NativeTVError.protocolFailure }
            data.append(byte)
        }
        return data
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
