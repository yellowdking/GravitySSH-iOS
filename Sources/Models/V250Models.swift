import Foundation

struct RemoteProxyStatus: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var enabled: Bool
    var listenPort: Int
    var httpProxyUrl: String
    var socksProxyUrl: String
    var viaAppProxy: Bool
    var transport: String
    var activeConns: Int
    var bytesTransferred: Int64

    init(
        sessionId: String = "",
        enabled: Bool = false,
        listenPort: Int = 0,
        httpProxyUrl: String = "",
        socksProxyUrl: String = "",
        viaAppProxy: Bool = false,
        transport: String = "",
        activeConns: Int = 0,
        bytesTransferred: Int64 = 0
    ) {
        self.sessionId = sessionId
        self.enabled = enabled
        self.listenPort = listenPort
        self.httpProxyUrl = httpProxyUrl
        self.socksProxyUrl = socksProxyUrl
        self.viaAppProxy = viaAppProxy
        self.transport = transport
        self.activeConns = activeConns
        self.bytesTransferred = bytesTransferred
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, enabled, listenPort, httpProxyUrl, socksProxyUrl
        case viaAppProxy, transport, activeConns, bytesTransferred
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        enabled = c.decodeBool(.enabled)
        listenPort = c.decodeInt(.listenPort)
        httpProxyUrl = c.decodeString(.httpProxyUrl)
        socksProxyUrl = c.decodeString(.socksProxyUrl)
        viaAppProxy = c.decodeBool(.viaAppProxy)
        transport = c.decodeString(.transport)
        activeConns = c.decodeInt(.activeConns)
        bytesTransferred = c.decodeInt64(.bytesTransferred)
    }
}

struct ProxyDownloadRequest: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var url: String
    var destPath: String
    var executeInTerminal: Bool
    var scriptArgs: String

    init(
        sessionId: String = "",
        url: String = "",
        destPath: String = "",
        executeInTerminal: Bool = false,
        scriptArgs: String = ""
    ) {
        self.sessionId = sessionId
        self.url = url
        self.destPath = destPath
        self.executeInTerminal = executeInTerminal
        self.scriptArgs = scriptArgs
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, url, destPath, executeInTerminal, scriptArgs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        url = c.decodeString(.url)
        destPath = c.decodeString(.destPath)
        executeInTerminal = c.decodeBool(.executeInTerminal)
        scriptArgs = c.decodeString(.scriptArgs)
    }
}

struct ProxyDownloadResult: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var url: String
    var savedPath: String
    var bytesWritten: Int64
    var executed: Bool

    init(
        sessionId: String = "",
        url: String = "",
        savedPath: String = "",
        bytesWritten: Int64 = 0,
        executed: Bool = false
    ) {
        self.sessionId = sessionId
        self.url = url
        self.savedPath = savedPath
        self.bytesWritten = bytesWritten
        self.executed = executed
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, url, savedPath, bytesWritten, executed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        url = c.decodeString(.url)
        savedPath = c.decodeString(.savedPath)
        bytesWritten = c.decodeInt64(.bytesWritten)
        executed = c.decodeBool(.executed)
    }
}

struct ProxyDownloadProgressEvent: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var url: String
    var destPath: String
    var bytesRead: Int64
    var totalBytes: Int64
    var percent: Int
    var message: String
    var done: Bool
    var error: String

    init(
        sessionId: String = "",
        url: String = "",
        destPath: String = "",
        bytesRead: Int64 = 0,
        totalBytes: Int64 = 0,
        percent: Int = 0,
        message: String = "",
        done: Bool = false,
        error: String = ""
    ) {
        self.sessionId = sessionId
        self.url = url
        self.destPath = destPath
        self.bytesRead = bytesRead
        self.totalBytes = totalBytes
        self.percent = percent
        self.message = message
        self.done = done
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, url, destPath, bytesRead, totalBytes, percent, message, done, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        url = c.decodeString(.url)
        destPath = c.decodeString(.destPath)
        bytesRead = c.decodeInt64(.bytesRead)
        totalBytes = c.decodeInt64(.totalBytes)
        percent = c.decodeInt(.percent)
        message = c.decodeString(.message)
        done = c.decodeBool(.done)
        error = c.decodeString(.error)
    }
}
