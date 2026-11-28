import Foundation

struct SessionInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { sessionId }
    var sessionId: String
    var serverId: String
    var serverName: String
    var host: String
    var port: Int
    var username: String
    var status: String
    var sftpReady: Bool
    var homeDir: String
    var currentDir: String
    var error: String
    var viaSummary: String
    var createdAt: String

    var isConnected: Bool { status == "connected" }
    var isConnecting: Bool { status == "connecting" || status == "reconnecting" }

    init(
        sessionId: String = "",
        serverId: String = "",
        serverName: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "",
        status: String = "connecting",
        sftpReady: Bool = false,
        homeDir: String = "/",
        currentDir: String = "",
        error: String = "",
        viaSummary: String = "",
        createdAt: String = ""
    ) {
        self.sessionId = sessionId
        self.serverId = serverId
        self.serverName = serverName
        self.host = host
        self.port = port
        self.username = username
        self.status = status
        self.sftpReady = sftpReady
        self.homeDir = homeDir
        self.currentDir = currentDir.isEmpty ? homeDir : currentDir
        self.error = error
        self.viaSummary = viaSummary
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, serverId, serverName, host, port, username
        case status, sftpReady, homeDir, currentDir, error, viaSummary, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        serverId = c.decodeString(.serverId)
        serverName = c.decodeString(.serverName)
        host = c.decodeString(.host)
        port = c.decodeInt(.port, default: 22)
        username = c.decodeString(.username)
        status = c.decodeString(.status, default: "disconnected")
        sftpReady = c.decodeBool(.sftpReady)
        let home = c.decodeString(.homeDir, default: "/")
        homeDir = home
        let cur = c.decodeString(.currentDir)
        currentDir = cur.isEmpty ? home : cur
        error = c.decodeString(.error)
        viaSummary = c.decodeString(.viaSummary)
        createdAt = c.decodeString(.createdAt)
    }
}

struct HostMetrics: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var supported: Bool
    var latencyMs: Int64
    var cpuPercent: Double
    var memUsedMb: Int64
    var memTotalMb: Int64
    var memPercent: Double
    var diskMount: String
    var diskPercent: Double
    var netRxKbps: Double
    var netTxKbps: Double
    var load1: Double
    var cores: Int
    var hasGpu: Bool
    var gpuUtil: Double
    var gpuName: String
    var updatedAt: String

    init(
        sessionId: String = "",
        supported: Bool = false,
        latencyMs: Int64 = 0,
        cpuPercent: Double = 0,
        memUsedMb: Int64 = 0,
        memTotalMb: Int64 = 0,
        memPercent: Double = 0,
        diskMount: String = "/",
        diskPercent: Double = 0,
        netRxKbps: Double = 0,
        netTxKbps: Double = 0,
        load1: Double = 0,
        cores: Int = 0,
        hasGpu: Bool = false,
        gpuUtil: Double = 0,
        gpuName: String = "",
        updatedAt: String = ""
    ) {
        self.sessionId = sessionId
        self.supported = supported
        self.latencyMs = latencyMs
        self.cpuPercent = cpuPercent
        self.memUsedMb = memUsedMb
        self.memTotalMb = memTotalMb
        self.memPercent = memPercent
        self.diskMount = diskMount
        self.diskPercent = diskPercent
        self.netRxKbps = netRxKbps
        self.netTxKbps = netTxKbps
        self.load1 = load1
        self.cores = cores
        self.hasGpu = hasGpu
        self.gpuUtil = gpuUtil
        self.gpuName = gpuName
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, supported, latencyMs, cpuPercent, memUsedMb, memTotalMb, memPercent
        case diskMount, diskPercent, netRxKbps, netTxKbps, load1, cores
        case hasGpu, gpuUtil, gpuName, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        supported = c.decodeBool(.supported)
        latencyMs = c.decodeInt64(.latencyMs)
        cpuPercent = c.decodeDouble(.cpuPercent)
        memUsedMb = c.decodeInt64(.memUsedMb)
        memTotalMb = c.decodeInt64(.memTotalMb)
        memPercent = c.decodeDouble(.memPercent)
        diskMount = c.decodeString(.diskMount, default: "/")
        diskPercent = c.decodeDouble(.diskPercent)
        netRxKbps = c.decodeDouble(.netRxKbps)
        netTxKbps = c.decodeDouble(.netTxKbps)
        load1 = c.decodeDouble(.load1)
        cores = c.decodeInt(.cores)
        hasGpu = c.decodeBool(.hasGpu)
        gpuUtil = c.decodeDouble(.gpuUtil)
        gpuName = c.decodeString(.gpuName)
        updatedAt = c.decodeString(.updatedAt)
    }
}

struct SFTPFileEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { path }
    var name: String
    var path: String
    var isDir: Bool
    var isSymlink: Bool
    var size: Int64
    var mode: String
    var modTime: String

    var formattedSize: String {
        if isDir { return "目录" }
        return ByteCountFormatter.string(fromByteCount: max(0, size), countStyle: .file)
    }

    init(
        name: String = "",
        path: String = "",
        isDir: Bool = false,
        isSymlink: Bool = false,
        size: Int64 = 0,
        mode: String = "",
        modTime: String = ""
    ) {
        self.name = name
        self.path = path
        self.isDir = isDir
        self.isSymlink = isSymlink
        self.size = size
        self.mode = mode
        self.modTime = modTime
    }

    enum CodingKeys: String, CodingKey {
        case name, path, isDir, isSymlink, size, mode, modTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.decodeString(.name)
        path = c.decodeString(.path)
        isDir = c.decodeBool(.isDir)
        isSymlink = c.decodeBool(.isSymlink)
        size = c.decodeInt64(.size)
        mode = c.decodeString(.mode)
        modTime = c.decodeString(.modTime)
    }
}

struct SFTPListResult: Codable, Equatable, Hashable, Sendable {
    var path: String
    var parent: String
    var entries: [SFTPFileEntry]

    init(path: String = "/", parent: String = "/", entries: [SFTPFileEntry] = []) {
        self.path = path
        self.parent = parent
        self.entries = entries
    }

    enum CodingKeys: String, CodingKey {
        case path, parent, entries
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.decodeString(.path, default: "/")
        parent = c.decodeString(.parent, default: "/")
        entries = c.decodeArray(.entries)
    }
}

struct RemoteFileContent: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { path }
    var path: String
    var content: String
    var size: Int64

    init(path: String = "", content: String = "", size: Int64 = 0) {
        self.path = path
        self.content = content
        self.size = size
    }

    enum CodingKeys: String, CodingKey {
        case path, content, size
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = c.decodeString(.path)
        content = c.decodeString(.content)
        size = c.decodeInt64(.size)
    }
}

struct TransferProgress: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { transferId }
    var transferId: String
    var sessionId: String
    var direction: String
    var fileName: String
    var remotePath: String
    var localPath: String
    var transferred: Int64
    var total: Int64
    var percent: Int
    var status: String
    var error: String

    init(
        transferId: String = "",
        sessionId: String = "",
        direction: String = "upload",
        fileName: String = "",
        remotePath: String = "",
        localPath: String = "",
        transferred: Int64 = 0,
        total: Int64 = 0,
        percent: Int = 0,
        status: String = "running",
        error: String = ""
    ) {
        self.transferId = transferId
        self.sessionId = sessionId
        self.direction = direction
        self.fileName = fileName
        self.remotePath = remotePath
        self.localPath = localPath
        self.transferred = transferred
        self.total = total
        self.percent = percent
        self.status = status
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case transferId, sessionId, direction, fileName, remotePath, localPath
        case transferred, total, percent, status, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transferId = c.decodeString(.transferId)
        sessionId = c.decodeString(.sessionId)
        direction = c.decodeString(.direction)
        fileName = c.decodeString(.fileName)
        remotePath = c.decodeString(.remotePath)
        localPath = c.decodeString(.localPath)
        transferred = c.decodeInt64(.transferred)
        total = c.decodeInt64(.total)
        percent = c.decodeInt(.percent)
        status = c.decodeString(.status)
        error = c.decodeString(.error)
    }
}

struct CompletionItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { "\(source):\(insertText):\(command)" }
    var command: String
    var description: String
    var category: String
    var source: String
    var insertText: String
    var score: Int

    init(
        command: String = "",
        description: String = "",
        category: String = "",
        source: String = "",
        insertText: String = "",
        score: Int = 0
    ) {
        self.command = command
        self.description = description
        self.category = category
        self.source = source
        self.insertText = insertText
        self.score = score
    }

    enum CodingKeys: String, CodingKey {
        case command, description, category, source, insertText, score
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = c.decodeString(.command)
        description = c.decodeString(.description)
        category = c.decodeString(.category)
        source = c.decodeString(.source)
        insertText = c.decodeString(.insertText)
        score = c.decodeInt(.score)
    }
}
