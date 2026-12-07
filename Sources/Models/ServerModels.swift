import Foundation

extension KeyedDecodingContainer {
    func decodeString(_ key: Key, default defaultValue: String = "") -> String {
        (try? decodeIfPresent(String.self, forKey: key)) ?? defaultValue
    }

    func decodeBool(_ key: Key, default defaultValue: Bool = false) -> Bool {
        (try? decodeIfPresent(Bool.self, forKey: key)) ?? defaultValue
    }

    func decodeInt(_ key: Key, default defaultValue: Int = 0) -> Int {
        (try? decodeIfPresent(Int.self, forKey: key)) ?? defaultValue
    }

    func decodeInt64(_ key: Key, default defaultValue: Int64 = 0) -> Int64 {
        (try? decodeIfPresent(Int64.self, forKey: key)) ?? defaultValue
    }

    func decodeDouble(_ key: Key, default defaultValue: Double = 0) -> Double {
        (try? decodeIfPresent(Double.self, forKey: key)) ?? defaultValue
    }

    func decodeArray<T: Decodable>(_ key: Key) -> [T] {
        (try? decodeIfPresent([T].self, forKey: key)) ?? []
    }
}

enum AuthType: String, Codable, CaseIterable, Hashable, Sendable {
    case password = "password"
    case key = "key"
    case both = "both"

    var label: String {
        switch self {
        case .password: return "密码"
        case .key: return "密钥"
        case .both: return "密码 + 密钥"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "password"
        self = AuthType(rawValue: raw) ?? .password
    }
}

enum ProxyType: String, Codable, CaseIterable, Hashable, Sendable {
    case none = "none"
    case socks5 = "socks5"
    case http = "http"

    var label: String {
        switch self {
        case .none: return "无"
        case .socks5: return "SOCKS5"
        case .http: return "HTTP"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "none"
        self = ProxyType(rawValue: raw) ?? .none
    }
}

enum JumpMode: String, Codable, CaseIterable, Hashable, Sendable {
    case none = "none"
    case server = "server"
    case custom = "custom"

    var label: String {
        switch self {
        case .none: return "无"
        case .server: return "已有主机"
        case .custom: return "自定义"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "none"
        self = JumpMode(rawValue: raw) ?? .none
    }
}

struct ProxyView: Codable, Equatable, Hashable, Sendable {
    var type: ProxyType
    var host: String
    var port: Int
    var username: String
    var hasPassword: Bool

    init(
        type: ProxyType = .none,
        host: String = "",
        port: Int = 1080,
        username: String = "",
        hasPassword: Bool = false
    ) {
        self.type = type
        self.host = host
        self.port = port
        self.username = username
        self.hasPassword = hasPassword
    }

    enum CodingKeys: String, CodingKey {
        case type, host, port, username, hasPassword
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decodeIfPresent(ProxyType.self, forKey: .type)) ?? .none
        host = c.decodeString(.host)
        port = c.decodeInt(.port, default: 1080)
        username = c.decodeString(.username)
        hasPassword = c.decodeBool(.hasPassword)
    }
}

struct JumpHostView: Codable, Equatable, Hashable, Sendable {
    var mode: JumpMode
    var serverId: String
    var host: String
    var port: Int
    var username: String
    var authType: AuthType
    var hasPassword: Bool
    var sshKeyId: String
    var useMainProxy: Bool

    init(
        mode: JumpMode = .none,
        serverId: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "",
        authType: AuthType = .password,
        hasPassword: Bool = false,
        sshKeyId: String = "",
        useMainProxy: Bool = false
    ) {
        self.mode = mode
        self.serverId = serverId
        self.host = host
        self.port = port
        self.username = username
        self.authType = authType
        self.hasPassword = hasPassword
        self.sshKeyId = sshKeyId
        self.useMainProxy = useMainProxy
    }

    enum CodingKeys: String, CodingKey {
        case mode, serverId, host, port, username, authType, hasPassword, sshKeyId, useMainProxy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(JumpMode.self, forKey: .mode)) ?? .none
        serverId = c.decodeString(.serverId)
        host = c.decodeString(.host)
        port = c.decodeInt(.port, default: 22)
        username = c.decodeString(.username)
        authType = (try? c.decodeIfPresent(AuthType.self, forKey: .authType)) ?? .password
        hasPassword = c.decodeBool(.hasPassword)
        sshKeyId = c.decodeString(.sshKeyId)
        useMainProxy = c.decodeBool(.useMainProxy)
    }
}

struct ServerView: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var group: String
    var color: String
    var host: String
    var port: Int
    var username: String
    var authType: AuthType
    var hasPassword: Bool
    var sshKeyId: String
    var proxy: ProxyView
    var jumpHost: JumpHostView
    var timeoutSeconds: Int
    var keepAliveSeconds: Int
    var defaultRemotePath: String
    var startupCommand: String
    var tmuxAutoAttach: Bool
    var tmuxSessionName: String
    var notes: String
    var createdAt: String
    var updatedAt: String
    var lastConnectedAt: String?

    var displayGroup: String {
        let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "默认分组" : trimmed
    }

    init(
        id: String = "",
        name: String = "",
        group: String = "",
        color: String = "#38BDF8",
        host: String = "",
        port: Int = 22,
        username: String = "root",
        authType: AuthType = .password,
        hasPassword: Bool = false,
        sshKeyId: String = "",
        proxy: ProxyView = ProxyView(),
        jumpHost: JumpHostView = JumpHostView(),
        timeoutSeconds: Int = 15,
        keepAliveSeconds: Int = 30,
        defaultRemotePath: String = "",
        startupCommand: String = "",
        tmuxAutoAttach: Bool = false,
        tmuxSessionName: String = "",
        notes: String = "",
        createdAt: String = "",
        updatedAt: String = "",
        lastConnectedAt: String? = nil
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.color = color
        self.host = host
        self.port = port
        self.username = username
        self.authType = authType
        self.hasPassword = hasPassword
        self.sshKeyId = sshKeyId
        self.proxy = proxy
        self.jumpHost = jumpHost
        self.timeoutSeconds = timeoutSeconds
        self.keepAliveSeconds = keepAliveSeconds
        self.defaultRemotePath = defaultRemotePath
        self.startupCommand = startupCommand
        self.tmuxAutoAttach = tmuxAutoAttach
        self.tmuxSessionName = tmuxSessionName
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastConnectedAt = lastConnectedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, group, color, host, port, username, authType, hasPassword, sshKeyId
        case proxy, jumpHost, timeoutSeconds, keepAliveSeconds, defaultRemotePath
        case startupCommand, tmuxAutoAttach, tmuxSessionName, notes, createdAt, updatedAt, lastConnectedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        name = c.decodeString(.name)
        group = c.decodeString(.group)
        color = c.decodeString(.color, default: "#38BDF8")
        host = c.decodeString(.host)
        port = c.decodeInt(.port, default: 22)
        username = c.decodeString(.username, default: "root")
        authType = (try? c.decodeIfPresent(AuthType.self, forKey: .authType)) ?? .password
        hasPassword = c.decodeBool(.hasPassword)
        sshKeyId = c.decodeString(.sshKeyId)
        proxy = (try? c.decodeIfPresent(ProxyView.self, forKey: .proxy)) ?? ProxyView()
        jumpHost = (try? c.decodeIfPresent(JumpHostView.self, forKey: .jumpHost)) ?? JumpHostView()
        timeoutSeconds = c.decodeInt(.timeoutSeconds, default: 15)
        keepAliveSeconds = c.decodeInt(.keepAliveSeconds, default: 30)
        defaultRemotePath = c.decodeString(.defaultRemotePath)
        startupCommand = c.decodeString(.startupCommand)
        tmuxAutoAttach = c.decodeBool(.tmuxAutoAttach)
        tmuxSessionName = c.decodeString(.tmuxSessionName)
        notes = c.decodeString(.notes)
        createdAt = c.decodeString(.createdAt)
        updatedAt = c.decodeString(.updatedAt)
        lastConnectedAt = try? c.decodeIfPresent(String.self, forKey: .lastConnectedAt)
    }

    func toSaveRequest(keepPasswords: Bool = true) -> ServerSaveRequest {
        ServerSaveRequest(
            id: id,
            name: name,
            group: group,
            color: color,
            host: host,
            port: port > 0 ? port : 22,
            username: username,
            authType: authType,
            password: "",
            keepExistingPassword: keepPasswords && hasPassword,
            sshKeyId: sshKeyId,
            proxy: ProxySaveReq(
                type: proxy.type,
                host: proxy.host,
                port: proxy.port > 0 ? proxy.port : 1080,
                username: proxy.username,
                password: "",
                keepExistingPassword: keepPasswords && proxy.hasPassword
            ),
            jumpHost: JumpSaveReq(
                mode: jumpHost.mode,
                serverId: jumpHost.serverId,
                host: jumpHost.host,
                port: jumpHost.port > 0 ? jumpHost.port : 22,
                username: jumpHost.username,
                authType: jumpHost.authType,
                password: "",
                keepExistingPassword: keepPasswords && jumpHost.hasPassword,
                sshKeyId: jumpHost.sshKeyId,
                useMainProxy: jumpHost.useMainProxy
            ),
            timeoutSeconds: timeoutSeconds > 0 ? timeoutSeconds : 15,
            keepAliveSeconds: keepAliveSeconds >= 0 ? keepAliveSeconds : 30,
            defaultRemotePath: defaultRemotePath,
            startupCommand: startupCommand,
            tmuxAutoAttach: tmuxAutoAttach,
            tmuxSessionName: tmuxSessionName,
            notes: notes
        )
    }
}

struct ProxySaveReq: Codable, Equatable, Hashable, Sendable {
    var type: ProxyType
    var host: String
    var port: Int
    var username: String
    var password: String
    var keepExistingPassword: Bool

    init(
        type: ProxyType = .none,
        host: String = "",
        port: Int = 1080,
        username: String = "",
        password: String = "",
        keepExistingPassword: Bool = false
    ) {
        self.type = type
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.keepExistingPassword = keepExistingPassword
    }
}

struct JumpSaveReq: Codable, Equatable, Hashable, Sendable {
    var mode: JumpMode
    var serverId: String
    var host: String
    var port: Int
    var username: String
    var authType: AuthType
    var password: String
    var keepExistingPassword: Bool
    var sshKeyId: String
    var useMainProxy: Bool

    init(
        mode: JumpMode = .none,
        serverId: String = "",
        host: String = "",
        port: Int = 22,
        username: String = "root",
        authType: AuthType = .password,
        password: String = "",
        keepExistingPassword: Bool = false,
        sshKeyId: String = "",
        useMainProxy: Bool = false
    ) {
        self.mode = mode
        self.serverId = serverId
        self.host = host
        self.port = port
        self.username = username
        self.authType = authType
        self.password = password
        self.keepExistingPassword = keepExistingPassword
        self.sshKeyId = sshKeyId
        self.useMainProxy = useMainProxy
    }
}

struct ServerSaveRequest: Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var group: String
    var color: String
    var host: String
    var port: Int
    var username: String
    var authType: AuthType
    var password: String
    var keepExistingPassword: Bool
    var sshKeyId: String
    var proxy: ProxySaveReq
    var jumpHost: JumpSaveReq
    var timeoutSeconds: Int
    var keepAliveSeconds: Int
    var defaultRemotePath: String
    var startupCommand: String
    var tmuxAutoAttach: Bool
    var tmuxSessionName: String
    var notes: String

    init(
        id: String = "", name: String = "", group: String = "", color: String = "#38BDF8",
        host: String = "", port: Int = 22, username: String = "root", authType: AuthType = .password,
        password: String = "", keepExistingPassword: Bool = false, sshKeyId: String = "",
        proxy: ProxySaveReq = ProxySaveReq(), jumpHost: JumpSaveReq = JumpSaveReq(),
        timeoutSeconds: Int = 15, keepAliveSeconds: Int = 30, defaultRemotePath: String = "",
        startupCommand: String = "", tmuxAutoAttach: Bool = false, tmuxSessionName: String = "", notes: String = ""
    ) {
        self.id = id; self.name = name; self.group = group; self.color = color
        self.host = host; self.port = port; self.username = username; self.authType = authType
        self.password = password; self.keepExistingPassword = keepExistingPassword; self.sshKeyId = sshKeyId
        self.proxy = proxy; self.jumpHost = jumpHost
        self.timeoutSeconds = timeoutSeconds; self.keepAliveSeconds = keepAliveSeconds
        self.defaultRemotePath = defaultRemotePath; self.startupCommand = startupCommand
        self.tmuxAutoAttach = tmuxAutoAttach; self.tmuxSessionName = tmuxSessionName; self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, name, group, color, host, port, username, authType, password, keepExistingPassword
        case sshKeyId, proxy, jumpHost, timeoutSeconds, keepAliveSeconds, defaultRemotePath
        case startupCommand, tmuxAutoAttach, tmuxSessionName, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id); name = c.decodeString(.name); group = c.decodeString(.group)
        color = c.decodeString(.color, default: "#38BDF8"); host = c.decodeString(.host)
        port = c.decodeInt(.port, default: 22); username = c.decodeString(.username, default: "root")
        authType = (try? c.decodeIfPresent(AuthType.self, forKey: .authType)) ?? .password
        password = c.decodeString(.password); keepExistingPassword = c.decodeBool(.keepExistingPassword)
        sshKeyId = c.decodeString(.sshKeyId)
        proxy = (try? c.decodeIfPresent(ProxySaveReq.self, forKey: .proxy)) ?? ProxySaveReq()
        jumpHost = (try? c.decodeIfPresent(JumpSaveReq.self, forKey: .jumpHost)) ?? JumpSaveReq()
        timeoutSeconds = c.decodeInt(.timeoutSeconds, default: 15)
        keepAliveSeconds = c.decodeInt(.keepAliveSeconds, default: 30)
        defaultRemotePath = c.decodeString(.defaultRemotePath); startupCommand = c.decodeString(.startupCommand)
        tmuxAutoAttach = c.decodeBool(.tmuxAutoAttach); tmuxSessionName = c.decodeString(.tmuxSessionName)
        notes = c.decodeString(.notes)
    }

    static func empty() -> ServerSaveRequest {
        ServerSaveRequest()
    }
}
