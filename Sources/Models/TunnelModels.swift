import Foundation

enum TunnelMode: String, Codable, CaseIterable, Hashable, Sendable {
    case local = "local"
    case remote = "remote"
    case dynamic = "dynamic"

    var label: String {
        switch self {
        case .local: return "本地"
        case .remote: return "远程"
        case .dynamic: return "动态"
        }
    }
}

struct TunnelRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var serverId: String
    var name: String
    var mode: String
    var bindHost: String
    var listenPort: Int
    var targetHost: String
    var targetPort: Int
    var autoStart: Bool
    var createdAt: String
    var updatedAt: String

    init(
        id: String = "", serverId: String = "", name: String = "", mode: String = "local",
        bindHost: String = "127.0.0.1", listenPort: Int = 1080, targetHost: String = "127.0.0.1",
        targetPort: Int = 80, autoStart: Bool = false, createdAt: String = "", updatedAt: String = ""
    ) {
        self.id = id; self.serverId = serverId; self.name = name; self.mode = mode
        self.bindHost = bindHost; self.listenPort = listenPort; self.targetHost = targetHost
        self.targetPort = targetPort; self.autoStart = autoStart
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, serverId, name, mode, bindHost, listenPort
        case targetHost, targetPort, autoStart, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        serverId = c.decodeString(.serverId)
        name = c.decodeString(.name)
        mode = c.decodeString(.mode, default: "local")
        bindHost = c.decodeString(.bindHost, default: "127.0.0.1")
        listenPort = c.decodeInt(.listenPort)
        targetHost = c.decodeString(.targetHost)
        targetPort = c.decodeInt(.targetPort)
        autoStart = c.decodeBool(.autoStart)
        createdAt = c.decodeString(.createdAt)
        updatedAt = c.decodeString(.updatedAt)
    }
}

struct TunnelView: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var serverId: String
    var name: String
    var mode: String
    var bindHost: String
    var listenPort: Int
    var targetHost: String
    var targetPort: Int
    var autoStart: Bool
    var createdAt: String
    var updatedAt: String
    var serverName: String
    var status: String
    var listenAddr: String
    var targetAddr: String
    var activeConns: Int
    var bytesTx: Int64
    var bytesRx: Int64
    var lastError: String

    var isRunning: Bool { status == "running" }

    var modeLabel: String {
        TunnelMode(rawValue: mode.lowercased())?.label ?? "本地"
    }

    var statusLabel: String {
        switch status.lowercased() {
        case "running": return "运行中"
        case "error": return "异常"
        default: return "已停止"
        }
    }

    var endpointSummary: String {
        let hostText = bindHost.isEmpty ? "127.0.0.1" : bindHost
        let fallbackListen = listenPort == 0 ? "\(hostText):随机" : "\(hostText):\(listenPort)"
        let listen = listenAddr.isEmpty ? fallbackListen : listenAddr
        if mode.lowercased() == "dynamic" {
            return targetAddr.isEmpty ? listen : "\(listen) → \(targetAddr)"
        }
        let target = targetAddr.isEmpty ? "\(targetHost):\(targetPort)" : targetAddr
        return "\(listen) → \(target)"
    }

    init(
        id: String = "", serverId: String = "", name: String = "", mode: String = "local",
        bindHost: String = "127.0.0.1", listenPort: Int = 1080, targetHost: String = "127.0.0.1",
        targetPort: Int = 80, autoStart: Bool = false, createdAt: String = "", updatedAt: String = "",
        serverName: String = "", status: String = "stopped", listenAddr: String = "",
        targetAddr: String = "", activeConns: Int = 0, bytesTx: Int64 = 0, bytesRx: Int64 = 0,
        lastError: String = ""
    ) {
        self.id = id; self.serverId = serverId; self.name = name; self.mode = mode
        self.bindHost = bindHost; self.listenPort = listenPort; self.targetHost = targetHost
        self.targetPort = targetPort; self.autoStart = autoStart
        self.createdAt = createdAt; self.updatedAt = updatedAt
        self.serverName = serverName; self.status = status
        self.listenAddr = listenAddr; self.targetAddr = targetAddr
        self.activeConns = activeConns; self.bytesTx = bytesTx; self.bytesRx = bytesRx
        self.lastError = lastError
    }

    enum CodingKeys: String, CodingKey {
        case id, serverId, name, mode, bindHost, listenPort
        case targetHost, targetPort, autoStart, createdAt, updatedAt
        case serverName, status, listenAddr, targetAddr
        case activeConns, bytesTx, bytesRx, lastError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        serverId = c.decodeString(.serverId)
        name = c.decodeString(.name)
        mode = c.decodeString(.mode, default: "local")
        bindHost = c.decodeString(.bindHost, default: "127.0.0.1")
        listenPort = c.decodeInt(.listenPort)
        targetHost = c.decodeString(.targetHost)
        targetPort = c.decodeInt(.targetPort)
        autoStart = c.decodeBool(.autoStart)
        createdAt = c.decodeString(.createdAt)
        updatedAt = c.decodeString(.updatedAt)
        serverName = c.decodeString(.serverName)
        status = c.decodeString(.status, default: "stopped")
        listenAddr = c.decodeString(.listenAddr)
        targetAddr = c.decodeString(.targetAddr)
        activeConns = c.decodeInt(.activeConns)
        bytesTx = c.decodeInt64(.bytesTx)
        bytesRx = c.decodeInt64(.bytesRx)
        lastError = c.decodeString(.lastError)
    }

    func toRule() -> TunnelRule {
        TunnelRule(
            id: id, serverId: serverId, name: name, mode: mode,
            bindHost: bindHost, listenPort: listenPort,
            targetHost: targetHost, targetPort: targetPort,
            autoStart: autoStart, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}
