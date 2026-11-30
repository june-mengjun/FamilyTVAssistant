import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct TransportInfo: Equatable, Sendable {
    public let state: String
    public let status: String
    public let speed: String
}

public enum DLNAError: Error, LocalizedError, Sendable {
    case invalidDescription
    case avTransportMissing
    case invalidResponse
    case httpResponse(Int, String)
    case soapResponse(String)
    case transportFields

    public var errorDescription: String? {
        switch self {
        case .invalidDescription: return "电视投屏服务信息无效"
        case .avTransportMissing: return "电视没有提供播放控制服务"
        case .invalidResponse: return "电视没有正确响应"
        case .httpResponse(let code, let detail): return "电视控制请求返回 HTTP \(code)（\(detail)）"
        case .soapResponse(let detail): return "电视控制响应格式异常（\(detail)）"
        case .transportFields: return "电视响应缺少有效的播放状态字段"
        }
    }
}

public final class DLNAController: NSObject, @unchecked Sendable {
    private let descriptionURL: URL
    private let session: URLSession
    private var cachedControlURL: URL?

    public init(
        televisionIP: String,
        port: Int = 49152,
        session: URLSession = .shared
    ) {
        self.descriptionURL = URL(
            string: "http://\(televisionIP):\(port)/description.xml"
        )!
        self.session = session
    }

    public func play(url: URL, title: String, onEvent: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        let metadata = """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1"><dc:title>\(xmlEscape(title))</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="http-get:*:video/mp4:*">\(xmlEscape(url.absoluteString))</res></item></DIDL-Lite>
        """
        _ = try await soap(
            action: "SetAVTransportURI",
            arguments: [
                ("InstanceID", "0"),
                ("CurrentURI", url.absoluteString),
                ("CurrentURIMetaData", metadata),
            ], onEvent: onEvent
        )
        _ = try await soap(action: "Play", arguments: [("InstanceID", "0"), ("Speed", "1")], onEvent: onEvent)
    }

    public func pause() async throws {
        _ = try await soap(action: "Pause", arguments: [("InstanceID", "0")])
    }

    public func resume() async throws {
        _ = try await soap(action: "Play", arguments: [("InstanceID", "0"), ("Speed", "1")])
    }

    public func stop() async throws {
        _ = try await soap(action: "Stop", arguments: [("InstanceID", "0")])
    }

    public func transportInfo() async throws -> TransportInfo {
        let data = try await soap(action: "GetTransportInfo", arguments: [("InstanceID", "0")])
        let parser = TransportInfoParser(data: data)
        guard let info = parser.parse() else { throw DLNAError.transportFields }
        return info
    }

    private func controlURL(onEvent: @Sendable (String) -> Void) async throws -> URL {
        if let cachedControlURL {
            onEvent("tv.description.cached")
            return cachedControlURL
        }
        var request = URLRequest(url: descriptionURL)
        request.timeoutInterval = 8
        onEvent("tv.description.request")
        let (data, response) = try await session.data(for: request)
        onEvent("tv.description.response \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DLNAError.invalidDescription
        }
        let parser = DescriptionParser(data: data)
        guard let path = parser.parse() else { throw DLNAError.avTransportMissing }
        let base = parser.urlBase.flatMap { URL(string: $0) } ?? descriptionURL
        // LEBO advertises this colon-containing relative path without a leading
        // slash. Explicitly mark it as relative so Foundation can resolve it.
        let reference = path == "_urn:schemas-upnp-org:service:AVTransport_control" ? "./" + path : path
        // iOS URLSession can send /./ literally; the old LEBO receiver rejects
        // that endpoint. Normalize here instead of relying on the HTTP stack.
        guard let resolved = URL(string: reference, relativeTo: base)?.absoluteURL.standardized,
              resolved.scheme == "http", resolved.host == descriptionURL.host,
              resolved.user == nil, resolved.password == nil else {
            throw DLNAError.invalidDescription
        }
        cachedControlURL = resolved
        return resolved
    }

    private func soap(action: String, arguments: [(String, String)], onEvent: @Sendable (String) -> Void = { _ in }) async throws -> Data {
        try Task.checkCancellation()
        let service = "urn:schemas-upnp-org:service:AVTransport:1"
        let body = arguments
            .map { "<\($0.0)>\(xmlEscape($0.1))</\($0.0)>" }
            .joined()
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(service)">\(body)</u:\(action)></s:Body></s:Envelope>
        """
        var request = URLRequest(url: try await controlURL(onEvent: onEvent))
        try Task.checkCancellation()
        request.httpMethod = "POST"
        request.httpBody = envelope.data(using: .utf8)
        request.timeoutInterval = 10
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        onEvent("tv.\(action).request")
        let (data, response) = try await session.data(for: request)
        onEvent("tv.\(action).response \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let fault = SOAPResponseParser(data: data, action: action)
            _ = fault.parse()
            throw DLNAError.httpResponse((response as? HTTPURLResponse)?.statusCode ?? 0, "bytes=\(data.count), \(fault.diagnostic)")
        }
        // Some receivers report SOAP faults with HTTP 200.
        let result = SOAPResponseParser(data: data, action: action)
        guard result.parse() else { throw DLNAError.soapResponse(result.diagnostic) }
        return data
    }

    private func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private final class DescriptionParser: NSObject, XMLParserDelegate {
    private let parser: XMLParser
    private var text = ""
    private var currentServiceType = ""
    private var currentControlURL = ""
    private var insideService = false
    private var result: String?
    private(set) var urlBase: String?

    init(data: Data) {
        parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        super.init()
        parser.delegate = self
    }

    func parse() -> String? {
        guard parser.parse(), let result, !result.isEmpty else { return nil }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "service" {
            insideService = true
            currentServiceType = ""
            currentControlURL = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "URLBase", !value.isEmpty { urlBase = value }
        if insideService && elementName == "serviceType" { currentServiceType = value }
        if insideService && elementName == "controlURL" { currentControlURL = value }
        if elementName == "service" {
            if currentServiceType == "urn:schemas-upnp-org:service:AVTransport:1" {
                result = currentControlURL
            }
            insideService = false
        }
        text = ""
    }
}

private final class SOAPResponseParser: NSObject, XMLParserDelegate {
    private let parser: XMLParser
    private let expected: String
    private var found = false
    private var fault = false
    private var faultCode = ""
    private var text = ""

    init(data: Data, action: String) {
        parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        expected = action + "Response"
        super.init()
        parser.delegate = self
    }

    func parse() -> Bool { parser.parse() && found && !fault }

    var diagnostic: String {
        "xml=\(parser.parserError.map { ($0 as NSError).code } ?? 0), response=\(found), fault=\(fault), upnp=\(faultCode)"
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "Fault" { fault = true }
        if elementName == expected { found = true }
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "errorCode" {
            faultCode = String(text.filter { $0.isNumber }.prefix(8))
        }
        text = ""
    }
}

private final class TransportInfoParser: NSObject, XMLParserDelegate {
    private let parser: XMLParser
    private var text = ""
    private var values: [String: String] = [:]

    init(data: Data) {
        parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        super.init()
        parser.delegate = self
    }

    func parse() -> TransportInfo? {
        guard parser.parse() else { return nil }
        guard let state = values["CurrentTransportState"],
              let status = values["CurrentTransportStatus"],
              let speed = values["CurrentSpeed"] else { return nil }
        return TransportInfo(state: state, status: status, speed: speed)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        values[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
    }
}
