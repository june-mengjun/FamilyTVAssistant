import Foundation
import Darwin

enum NVASetupError: Error {
    case malformedResponse, rejected(Int), unavailable
}

/// The installed receiver's PlayUrl protocol. ACK means accepted, not rendered.
enum NVAProtocol {
    // Do not depend on an optional reason phrase/trailing space. Log only the
    // numeric status, never session headers, identifiers or media URLs.
    static func validateSetup(_ header: [UInt8], diagnostic: (String) -> Void) throws {
        guard header.count <= 16384,
              let text = String(bytes: header, encoding: .utf8),
              text.hasSuffix("\r\n\r\n"),
              let line = text.components(separatedBy: "\r\n").first else {
            diagnostic("native.receiver.setup.malformed")
            throw NVASetupError.malformedResponse
        }
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "NVA/1.0",
              parts[1].count == 3, parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let status = Int(parts[1]) else {
            diagnostic("native.receiver.setup.malformed")
            throw NVASetupError.malformedResponse
        }
        diagnostic("native.receiver.setup.status.\(status)")
        if status == 200 { return }
        if status == 503 { throw NVASetupError.unavailable }
        throw NVASetupError.rejected(status)
    }

    static func word(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
    static func value(_ bytes: [UInt8]) -> UInt32 {
        bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }
    static func playURLPayload(url: URL, title: String) throws -> Data {
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil,
              url.absoluteString.utf8.count < 16384, title.utf8.count < 4096 else {
            throw NativeTVError.invalidVideo
        }
        return try JSONSerialization.data(withJSONObject: ["url": url.absoluteString, "title": title])
    }
    static func playFrame(_ payload: Data, sequence: UInt32) throws -> [UInt8] {
        guard payload.count <= 32768 else { throw NativeTVError.protocolFailure }
        return [0xe0, 3] + word(sequence) + [1, 7] + Array("Command".utf8)
            + [7] + Array("PlayUrl".utf8) + word(UInt32(payload.count)) + payload
    }
    static func stopFrame(sequence: UInt32) -> [UInt8] {
        [0xe0, 2] + word(sequence) + [1, 7] + Array("Command".utf8)
            + [4] + Array("Stop".utf8)
    }
}

final class NVASession {
    private let fd: Int32
    private let ip: String
    private var deadline = ProcessInfo.processInfo.systemUptime + 4
    private var prepared = false
    init(ip: String, readyDeadline: TimeInterval? = nil) throws {
        guard TelevisionAddress.normalized(ip) != nil else { throw NativeTVError.connection }
        self.ip = ip
        if let readyDeadline { deadline = min(deadline, readyDeadline) }
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NativeTVError.connection }
        do {
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(9958).bigEndian
            guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else { throw NativeTVError.connection }
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if result != 0 {
                guard errno == EINPROGRESS else { throw NativeTVError.connection }
                try wait(Int16(POLLOUT))
                var error: Int32 = 0
                var size = socklen_t(MemoryLayout.size(ofValue: error))
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else {
                    throw NativeTVError.connection
                }
            }
        } catch { close(fd); throw error }
    }
    deinit { close(fd) }
    private func wait(_ event: Int16) throws {
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw NativeTVError.connection }
            var p = pollfd(fd: fd, events: event, revents: 0)
            let result = poll(&p, 1, 200)
            if result > 0 { return }
            if result < 0 && errno != EINTR { throw NativeTVError.connection }
        }
    }
    private func send(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            try wait(Int16(POLLOUT))
            let n = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!.advanced(by: offset), bytes.count - offset, 0) }
            if n > 0 { offset += n }
            else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw NativeTVError.connection }
        }
    }
    private func read(_ count: Int) throws -> [UInt8] {
        guard (0...65536).contains(count) else { throw NativeTVError.protocolFailure }
        var bytes = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            try wait(Int16(POLLIN))
            let n = bytes.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: offset), count - offset, 0) }
            if n > 0 { offset += n }
            else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw NativeTVError.connection }
        }
        return bytes
    }
    func play(_ payload: Data) throws {
        try request(NVAProtocol.playFrame(payload, sequence: 1))
    }
    func stop() throws {
        try request(NVAProtocol.stopFrame(sequence: 1))
    }
    private func request(_ frame: [UInt8]) throws {
        if !prepared { try prepare() }
        deadline = ProcessInfo.processInfo.systemUptime + 12
        try Task.checkCancellation()
        try send(frame)
        try receiveAcknowledgement()
    }
    /// Safe to retry on a fresh socket: no playback command has been sent.
    func prepare(diagnostic: (String) -> Void = { _ in }) throws {
        guard !prepared else { return }
        let setup = "SETUP /projection NVA/1.0\r\nSession: \(UUID().uuidString)\r\nNvaVersion: 1\r\nConnection: Keep-Alive\r\nUUID: Y\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))ABC\r\nUser-Agent: FamilyTVAssistant/0.1\r\nHost: \(ip):9958\r\n\r\n"
        try send(Array(setup.utf8))
        var header: [UInt8] = []
        while !header.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard header.count < 16384 else {
                diagnostic("native.receiver.setup.oversized")
                throw NVASetupError.malformedResponse
            }
            header += try read(1)
        }
        try NVAProtocol.validateSetup(header, diagnostic: diagnostic)
        prepared = true
    }
    private func receiveAcknowledgement() throws {
        while true {
            let h = try read(6)
            let sequence = Array(h[2..<6])
            switch h[0] {
            case 0xe4:
                guard h[1] == 0 else { throw NativeTVError.protocolFailure }
                try send([0xc0, 0] + sequence)
            case 0xe0:
                guard h[1] == 2 || h[1] == 3, try read(1) == [1] else { throw NativeTVError.protocolFailure }
                _ = try read(Int(read(1)[0]))
                _ = try read(Int(read(1)[0]))
                if h[1] == 3 { _ = try read(Int(NVAProtocol.value(read(4)))) }
                try send([0xc0, 0] + sequence)
            case 0xc0:
                guard h[1] <= 1 else { throw NativeTVError.protocolFailure }
                if h[1] == 1 { _ = try read(Int(NVAProtocol.value(read(4)))) }
                if NVAProtocol.value(sequence) == 1 { return }
            default: throw NativeTVError.protocolFailure
            }
        }
    }
}
