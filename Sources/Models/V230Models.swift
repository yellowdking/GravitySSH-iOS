import Foundation

// MARK: - App Proxy Test

struct AppProxyTestPayload: Codable, Equatable, Hashable, Sendable {
    var type: String
    var host: String
    var port: Int
    var username: String
    var password: String

    init(
        type: String = "http",
        host: String = "",
        port: Int = 0,
        username: String = "",
        password: String = ""
    ) {
        self.type = type
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }
}

struct ProxyTestResult: Codable, Equatable, Hashable, Sendable {
    var ok: Bool
    var latencyMs: Int64
    var message: String

    init(ok: Bool = false, latencyMs: Int64 = 0, message: String = "") {
        self.ok = ok
        self.latencyMs = latencyMs
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case ok, latencyMs, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = c.decodeBool(.ok)
        latencyMs = c.decodeInt64(.latencyMs)
        message = c.decodeString(.message)
    }
}

// MARK: - Native setip Models

struct SetipProvinceInfo: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { short.isEmpty ? code : short }
    var index: Int
    var code: String
    var name: String
    var short: String

    init(index: Int = 0, code: String = "", name: String = "", short: String = "") {
        self.index = index
        self.code = code
        self.name = name
        self.short = short
    }

    enum CodingKeys: String, CodingKey {
        case index, code, name, short
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = c.decodeInt(.index)
        code = c.decodeString(.code)
        name = c.decodeString(.name)
        short = c.decodeString(.short)
    }

    static let defaultCatalog: [SetipProvinceInfo] = [
        SetipProvinceInfo(index: 1, code: "110000", name: "北京", short: "bj"),
        SetipProvinceInfo(index: 2, code: "120000", name: "天津", short: "tj"),
        SetipProvinceInfo(index: 3, code: "130000", name: "河北", short: "he"),
        SetipProvinceInfo(index: 4, code: "140000", name: "山西", short: "sx"),
        SetipProvinceInfo(index: 5, code: "150000", name: "内蒙古", short: "nm"),
        SetipProvinceInfo(index: 6, code: "210000", name: "辽宁", short: "ln"),
        SetipProvinceInfo(index: 7, code: "220000", name: "吉林", short: "jl"),
        SetipProvinceInfo(index: 8, code: "230000", name: "黑龙江", short: "hl"),
        SetipProvinceInfo(index: 9, code: "310000", name: "上海", short: "sh"),
        SetipProvinceInfo(index: 10, code: "320000", name: "江苏", short: "js"),
        SetipProvinceInfo(index: 11, code: "330000", name: "浙江", short: "zj"),
        SetipProvinceInfo(index: 12, code: "340000", name: "安徽", short: "ah"),
        SetipProvinceInfo(index: 13, code: "350000", name: "福建", short: "fj"),
        SetipProvinceInfo(index: 14, code: "360000", name: "江西", short: "jx"),
        SetipProvinceInfo(index: 15, code: "370000", name: "山东", short: "sd"),
        SetipProvinceInfo(index: 16, code: "410000", name: "河南", short: "ha"),
        SetipProvinceInfo(index: 17, code: "420000", name: "湖北", short: "hb"),
        SetipProvinceInfo(index: 18, code: "430000", name: "湖南", short: "hn"),
        SetipProvinceInfo(index: 19, code: "440000", name: "广东", short: "gd"),
        SetipProvinceInfo(index: 20, code: "450000", name: "广西", short: "gx"),
        SetipProvinceInfo(index: 21, code: "460000", name: "海南", short: "hi"),
        SetipProvinceInfo(index: 22, code: "500000", name: "重庆", short: "cq"),
        SetipProvinceInfo(index: 23, code: "510000", name: "四川", short: "sc"),
        SetipProvinceInfo(index: 24, code: "520000", name: "贵州", short: "gz"),
        SetipProvinceInfo(index: 25, code: "530000", name: "云南", short: "yn"),
        SetipProvinceInfo(index: 26, code: "540000", name: "西藏", short: "xz"),
        SetipProvinceInfo(index: 27, code: "610000", name: "陕西", short: "sn"),
        SetipProvinceInfo(index: 28, code: "620000", name: "甘肃", short: "gs"),
        SetipProvinceInfo(index: 29, code: "630000", name: "青海", short: "qh"),
        SetipProvinceInfo(index: 30, code: "640000", name: "宁夏", short: "nx"),
        SetipProvinceInfo(index: 31, code: "650000", name: "新疆", short: "xj"),
        SetipProvinceInfo(index: 32, code: "710000", name: "台湾", short: "tw"),
        SetipProvinceInfo(index: 33, code: "810000", name: "香港", short: "hk"),
        SetipProvinceInfo(index: 34, code: "820000", name: "澳门", short: "mo")
    ]

    private static let nameByShort: [String: String] = {
        var map: [String: String] = ["china": "全国除港澳台", "cn": "全国"]
        for item in defaultCatalog {
            map[item.short] = item.name
            map[item.code] = item.name
        }
        return map
    }()

    static func displayRegions(_ raw: String) -> String {
        let tokens = raw.split(whereSeparator: { $0 == "," || $0 == "_" || $0 == " " || $0 == "，" || $0 == "、" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if tokens.isEmpty { return raw }
        return tokens.map { tok in
            nameByShort[tok.lowercased()] ?? tok
        }.joined(separator: "、")
    }
}

struct SetipComboPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var regions: [String]
    var comboKey: String
    var updatedAt: String

    init(
        id: String = "",
        name: String = "",
        regions: [String] = [],
        comboKey: String = "",
        updatedAt: String = ""
    ) {
        self.id = id
        self.name = name
        self.regions = regions
        self.comboKey = comboKey
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, regions, comboKey, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id)
        name = c.decodeString(.name)
        regions = c.decodeArray(.regions)
        comboKey = c.decodeString(.comboKey)
        updatedAt = c.decodeString(.updatedAt)
    }
}

struct SetipRuleSpec: Codable, Equatable, Hashable, Sendable {
    var ports: String
    var regions: String
    var enabled: Bool
    var label: String

    init(ports: String = "", regions: String = "", enabled: Bool = true, label: String = "") {
        self.ports = ports
        self.regions = regions
        self.enabled = enabled
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case ports, regions, enabled, label
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ports = c.decodeString(.ports)
        regions = c.decodeString(.regions)
        enabled = c.decodeBool(.enabled, default: true)
        label = c.decodeString(.label)
    }
}

struct SetipPortForwardSpec: Codable, Equatable, Hashable, Sendable {
    var listenPort: String
    var targetHost: String
    var targetPort: String
    var proto: String
    var geoip: String
    var label: String
    var enabled: Bool

    init(
        listenPort: String = "",
        targetHost: String = "",
        targetPort: String = "",
        proto: String = "tcp",
        geoip: String = "",
        label: String = "",
        enabled: Bool = true
    ) {
        self.listenPort = listenPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.proto = proto
        self.geoip = geoip
        self.label = label
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case listenPort, targetHost, targetPort, proto, geoip, label, enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listenPort = c.decodeString(.listenPort)
        targetHost = c.decodeString(.targetHost)
        targetPort = c.decodeString(.targetPort)
        proto = c.decodeString(.proto, default: "tcp")
        geoip = c.decodeString(.geoip)
        label = c.decodeString(.label)
        enabled = c.decodeBool(.enabled, default: true)
    }
}

struct SetipServerConfig: Codable, Equatable, Hashable, Sendable {
    var serverId: String
    var mode: String
    var rules: [SetipRuleSpec]
    var forwards: [SetipPortForwardSpec]
    var whitelistV4: String
    var whitelistV6: String
    var enableNpm: Bool
    var npmGroups: [String]
    var npmCfRealIp: Bool
    var lastPushedListAt: String
    var lastPushedScriptVersion: String?
    var lastAppliedAt: String

    init(
        serverId: String = "",
        mode: String = "local",
        rules: [SetipRuleSpec] = [],
        forwards: [SetipPortForwardSpec] = [],
        whitelistV4: String = "",
        whitelistV6: String = "",
        enableNpm: Bool = false,
        npmGroups: [String] = [],
        npmCfRealIp: Bool = false,
        lastPushedListAt: String = "",
        lastPushedScriptVersion: String? = nil,
        lastAppliedAt: String = ""
    ) {
        self.serverId = serverId
        self.mode = mode
        self.rules = rules
        self.forwards = forwards
        self.whitelistV4 = whitelistV4
        self.whitelistV6 = whitelistV6
        self.enableNpm = enableNpm
        self.npmGroups = npmGroups
        self.npmCfRealIp = npmCfRealIp
        self.lastPushedListAt = lastPushedListAt
        self.lastPushedScriptVersion = lastPushedScriptVersion
        self.lastAppliedAt = lastAppliedAt
    }

    enum CodingKeys: String, CodingKey {
        case serverId, mode, rules, forwards, whitelistV4, whitelistV6
        case enableNpm, npmGroups, npmCfRealIp, lastPushedListAt, lastPushedScriptVersion, lastAppliedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverId = c.decodeString(.serverId)
        let rawMode = c.decodeString(.mode, default: "local")
        mode = rawMode == "server" ? "server" : "local"
        rules = c.decodeArray(.rules)
        forwards = c.decodeArray(.forwards)
        whitelistV4 = c.decodeString(.whitelistV4)
        whitelistV6 = c.decodeString(.whitelistV6)
        enableNpm = c.decodeBool(.enableNpm)
        npmGroups = c.decodeArray(.npmGroups)
        npmCfRealIp = c.decodeBool(.npmCfRealIp)
        lastPushedListAt = c.decodeString(.lastPushedListAt)
        lastPushedScriptVersion = try? c.decodeIfPresent(String.self, forKey: .lastPushedScriptVersion)
        lastAppliedAt = c.decodeString(.lastAppliedAt)
    }
}

struct SetipListCacheStatus: Codable, Equatable, Hashable, Sendable {
    var ready: Bool
    var updatedAt: String
    var scriptVersion: String?
    var scriptSha256: String?
    var fileCount: Int
    var comboCount: Int
    var totalBytes: Int64
    var combos: [SetipComboPreset]
    var provinces: [SetipProvinceInfo]

    init(
        ready: Bool = false,
        updatedAt: String = "",
        scriptVersion: String? = nil,
        scriptSha256: String? = nil,
        fileCount: Int = 0,
        comboCount: Int = 0,
        totalBytes: Int64 = 0,
        combos: [SetipComboPreset] = [],
        provinces: [SetipProvinceInfo] = SetipProvinceInfo.defaultCatalog
    ) {
        self.ready = ready
        self.updatedAt = updatedAt
        self.scriptVersion = scriptVersion
        self.scriptSha256 = scriptSha256
        self.fileCount = fileCount
        self.comboCount = comboCount
        self.totalBytes = totalBytes
        self.combos = combos
        self.provinces = provinces
    }

    enum CodingKeys: String, CodingKey {
        case ready, updatedAt, scriptVersion, scriptSha256, fileCount, comboCount, totalBytes, combos, provinces
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ready = c.decodeBool(.ready)
        updatedAt = c.decodeString(.updatedAt)
        scriptVersion = try? c.decodeIfPresent(String.self, forKey: .scriptVersion)
        scriptSha256 = try? c.decodeIfPresent(String.self, forKey: .scriptSha256)
        fileCount = c.decodeInt(.fileCount)
        comboCount = c.decodeInt(.comboCount)
        totalBytes = c.decodeInt64(.totalBytes)
        combos = c.decodeArray(.combos)
        let decodedProvinces: [SetipProvinceInfo] = c.decodeArray(.provinces)
        provinces = decodedProvinces.isEmpty ? SetipProvinceInfo.defaultCatalog : decodedProvinces
    }
}

struct SetipInspectResult: Codable, Equatable, Hashable, Sendable {
    var serverId: String
    var installed: Bool
    var version: String
    var localScriptVersion: String?
    var needsScriptUpgrade: Bool?
    var mode: String
    var paused: Bool
    var enableCron: Bool
    var rules: [SetipRuleSpec]
    var forwards: [SetipPortForwardSpec]
    var whitelistV4: String
    var whitelistV6: String
    var enableNpm: Bool
    var npmGroups: [String]
    var npmCfRealIp: Bool
    var cacheFileCount: Int
    var serverListUpdatedAt: String
    var localListUpdatedAt: String
    var needsListPush: Bool

    init(
        serverId: String = "",
        installed: Bool = false,
        version: String = "",
        localScriptVersion: String? = nil,
        needsScriptUpgrade: Bool? = nil,
        mode: String = "local",
        paused: Bool = false,
        enableCron: Bool = false,
        rules: [SetipRuleSpec] = [],
        forwards: [SetipPortForwardSpec] = [],
        whitelistV4: String = "",
        whitelistV6: String = "",
        enableNpm: Bool = false,
        npmGroups: [String] = [],
        npmCfRealIp: Bool = false,
        cacheFileCount: Int = 0,
        serverListUpdatedAt: String = "",
        localListUpdatedAt: String = "",
        needsListPush: Bool = false
    ) {
        self.serverId = serverId
        self.installed = installed
        self.version = version
        self.localScriptVersion = localScriptVersion
        self.needsScriptUpgrade = needsScriptUpgrade
        self.mode = mode
        self.paused = paused
        self.enableCron = enableCron
        self.rules = rules
        self.forwards = forwards
        self.whitelistV4 = whitelistV4
        self.whitelistV6 = whitelistV6
        self.enableNpm = enableNpm
        self.npmGroups = npmGroups
        self.npmCfRealIp = npmCfRealIp
        self.cacheFileCount = cacheFileCount
        self.serverListUpdatedAt = serverListUpdatedAt
        self.localListUpdatedAt = localListUpdatedAt
        self.needsListPush = needsListPush
    }

    enum CodingKeys: String, CodingKey {
        case serverId, installed, version, localScriptVersion, needsScriptUpgrade, mode, paused, enableCron
        case rules, forwards, whitelistV4, whitelistV6, enableNpm, npmGroups, npmCfRealIp
        case cacheFileCount, serverListUpdatedAt, localListUpdatedAt, needsListPush
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverId = c.decodeString(.serverId)
        installed = c.decodeBool(.installed)
        version = c.decodeString(.version)
        localScriptVersion = try? c.decodeIfPresent(String.self, forKey: .localScriptVersion)
        needsScriptUpgrade = try? c.decodeIfPresent(Bool.self, forKey: .needsScriptUpgrade)
        let rawMode = c.decodeString(.mode, default: "local")
        mode = rawMode == "server" ? "server" : "local"
        paused = c.decodeBool(.paused)
        enableCron = c.decodeBool(.enableCron)
        rules = c.decodeArray(.rules)
        forwards = c.decodeArray(.forwards)
        whitelistV4 = c.decodeString(.whitelistV4)
        whitelistV6 = c.decodeString(.whitelistV6)
        enableNpm = c.decodeBool(.enableNpm)
        npmGroups = c.decodeArray(.npmGroups)
        npmCfRealIp = c.decodeBool(.npmCfRealIp)
        cacheFileCount = c.decodeInt(.cacheFileCount)
        serverListUpdatedAt = c.decodeString(.serverListUpdatedAt)
        localListUpdatedAt = c.decodeString(.localListUpdatedAt)
        needsListPush = c.decodeBool(.needsListPush)
    }
}

struct SetipSyncPromptEvent: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var serverId: String
    var serverName: String
    var serverListAt: String
    var localListAt: String
    var serverScriptVersion: String?
    var localScriptVersion: String?
    var needsScriptUpgrade: Bool?
    var needsListRefresh: Bool

    init(
        sessionId: String = "",
        serverId: String = "",
        serverName: String = "",
        serverListAt: String = "",
        localListAt: String = "",
        serverScriptVersion: String? = nil,
        localScriptVersion: String? = nil,
        needsScriptUpgrade: Bool? = nil,
        needsListRefresh: Bool = false
    ) {
        self.sessionId = sessionId
        self.serverId = serverId
        self.serverName = serverName
        self.serverListAt = serverListAt
        self.localListAt = localListAt
        self.serverScriptVersion = serverScriptVersion
        self.localScriptVersion = localScriptVersion
        self.needsScriptUpgrade = needsScriptUpgrade
        self.needsListRefresh = needsListRefresh
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, serverId, serverName, serverListAt, localListAt
        case serverScriptVersion, localScriptVersion, needsScriptUpgrade, needsListRefresh
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        serverId = c.decodeString(.serverId)
        serverName = c.decodeString(.serverName)
        serverListAt = c.decodeString(.serverListAt)
        localListAt = c.decodeString(.localListAt)
        serverScriptVersion = try? c.decodeIfPresent(String.self, forKey: .serverScriptVersion)
        localScriptVersion = try? c.decodeIfPresent(String.self, forKey: .localScriptVersion)
        needsScriptUpgrade = try? c.decodeIfPresent(Bool.self, forKey: .needsScriptUpgrade)
        needsListRefresh = c.decodeBool(.needsListRefresh)
    }
}

// MARK: - Compose Update Watcher & Docker Proxy Pull Models

struct ComposeImageUpdateItem: Codable, Equatable, Hashable, Sendable {
    var service: String
    var image: String
    var localDigest: String
    var remoteDigest: String
    var hasUpdate: Bool

    init(
        service: String = "",
        image: String = "",
        localDigest: String = "",
        remoteDigest: String = "",
        hasUpdate: Bool = false
    ) {
        self.service = service
        self.image = image
        self.localDigest = localDigest
        self.remoteDigest = remoteDigest
        self.hasUpdate = hasUpdate
    }

    enum CodingKeys: String, CodingKey {
        case service, image, localDigest, remoteDigest, hasUpdate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        service = c.decodeString(.service)
        image = c.decodeString(.image)
        localDigest = c.decodeString(.localDigest)
        remoteDigest = c.decodeString(.remoteDigest)
        hasUpdate = c.decodeBool(.hasUpdate)
    }
}

struct ComposeUpdatePrompt: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var serverId: String
    var dir: String
    var composeFile: String
    var images: [ComposeImageUpdateItem]
    var checkedAt: String

    init(
        sessionId: String = "",
        serverId: String = "",
        dir: String = "",
        composeFile: String = "",
        images: [ComposeImageUpdateItem] = [],
        checkedAt: String = ""
    ) {
        self.sessionId = sessionId
        self.serverId = serverId
        self.dir = dir
        self.composeFile = composeFile
        self.images = images
        self.checkedAt = checkedAt
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, serverId, dir, composeFile, images, checkedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        serverId = c.decodeString(.serverId)
        dir = c.decodeString(.dir)
        composeFile = c.decodeString(.composeFile)
        images = c.decodeArray(.images)
        checkedAt = c.decodeString(.checkedAt)
    }
}

struct ComposeUpdateProgressEvent: Codable, Equatable, Hashable, Sendable {
    var sessionId: String
    var dir: String
    var mode: String
    var stage: String
    var percent: Int
    var message: String
    var done: Bool
    var error: String

    init(
        sessionId: String = "",
        dir: String = "",
        mode: String = "direct",
        stage: String = "",
        percent: Int = 0,
        message: String = "",
        done: Bool = false,
        error: String = ""
    ) {
        self.sessionId = sessionId
        self.dir = dir
        self.mode = mode
        self.stage = stage
        self.percent = percent
        self.message = message
        self.done = done
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, dir, mode, stage, percent, message, done, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId)
        dir = c.decodeString(.dir)
        mode = c.decodeString(.mode, default: "direct")
        stage = c.decodeString(.stage)
        percent = c.decodeInt(.percent)
        message = c.decodeString(.message)
        done = c.decodeBool(.done)
        error = c.decodeString(.error)
    }
}
