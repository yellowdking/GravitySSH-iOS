import CryptoKit
import Foundation

enum AppTab: Int, CaseIterable, Hashable, Sendable {
    case servers = 0, terminal = 1, settings = 2
}

enum TouchCursorMode: String, CaseIterable, Codable, Hashable, Sendable {
    case auto = "auto", cursor = "cursor", scroll = "scroll"

    var label: String {
        switch self {
        case .auto: return "自动"
        case .cursor: return "光标"
        case .scroll: return "滚屏"
        }
    }

    func next() -> TouchCursorMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .auto }
        return all[(idx + 1) % all.count]
    }
}

enum TouchSensitivity: String, CaseIterable, Codable, Hashable, Sendable {
    case fine = "fine", standard = "standard", fast = "fast"

    var label: String {
        switch self {
        case .fine: return "精细"
        case .standard: return "标准"
        case .fast: return "疾速"
        }
    }

    var baseScale: CGFloat {
        switch self {
        case .fine: return 0.72
        case .standard: return 1.0
        case .fast: return 1.35
        }
    }

    var maxGain: CGFloat {
        switch self {
        case .fine: return 3.0
        case .standard: return 5.0
        case .fast: return 7.0
        }
    }

    func next() -> TouchSensitivity {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .standard }
        return all[(idx + 1) % all.count]
    }

    init(from decoder: Decoder) throws {
        let raw = ((try? decoder.singleValueContainer().decode(String.self)) ?? "standard").lowercased()
        switch raw {
        case "fine", "precise": self = .fine
        case "fast": self = .fast
        default: self = .standard
        }
    }
}

struct ToastMessage: Identifiable, Equatable, Sendable {
    let id: UUID
    let text: String
    let isError: Bool

    init(id: UUID = UUID(), text: String, isError: Bool = false) {
        self.id = id; self.text = text; self.isError = isError
    }
}

struct VaultLockState: Codable, Equatable, Hashable, Sendable {
    var locked: Bool
    var hasPassword: Bool
    var vaultPath: String
    var schemaVersion: Int

    init(locked: Bool = false, hasPassword: Bool = false, vaultPath: String = "", schemaVersion: Int = 6) {
        self.locked = locked; self.hasPassword = hasPassword
        self.vaultPath = vaultPath; self.schemaVersion = schemaVersion
    }

    enum CodingKeys: String, CodingKey { case locked, hasPassword, vaultPath, schemaVersion }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        locked = c.decodeBool(.locked); hasPassword = c.decodeBool(.hasPassword)
        vaultPath = c.decodeString(.vaultPath); schemaVersion = c.decodeInt(.schemaVersion, default: 6)
    }
}

struct SSHKeyMeta: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var keyType: String
    var fingerprint: String
    var publicKey: String
    var hasPassphrase: Bool
    var comment: String
    var usageCount: Int
    var createdAt: String

    init(
        id: String = "", name: String = "", keyType: String = "", fingerprint: String = "",
        publicKey: String = "", hasPassphrase: Bool = false, comment: String = "",
        usageCount: Int = 0, createdAt: String = ""
    ) {
        self.id = id; self.name = name; self.keyType = keyType; self.fingerprint = fingerprint
        self.publicKey = publicKey; self.hasPassphrase = hasPassphrase; self.comment = comment
        self.usageCount = usageCount; self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, keyType, fingerprint, publicKey, hasPassphrase, comment, usageCount, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id); name = c.decodeString(.name); keyType = c.decodeString(.keyType)
        fingerprint = c.decodeString(.fingerprint); publicKey = c.decodeString(.publicKey)
        hasPassphrase = c.decodeBool(.hasPassphrase); comment = c.decodeString(.comment)
        usageCount = c.decodeInt(.usageCount); createdAt = c.decodeString(.createdAt)
    }
}

struct KeyDeployResult: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { serverId }
    var serverId: String
    var serverName: String
    var ok: Bool
    var message: String

    init(serverId: String = "", serverName: String = "", ok: Bool = false, message: String = "") {
        self.serverId = serverId; self.serverName = serverName; self.ok = ok; self.message = message
    }

    enum CodingKeys: String, CodingKey { case serverId, serverName, ok, message }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverId = c.decodeString(.serverId); serverName = c.decodeString(.serverName)
        ok = c.decodeBool(.ok); message = c.decodeString(.message)
    }
}

struct CommandShortcut: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var command: String
    var description: String
    var category: String
    var autoExecute: Bool
    var pinned: Bool
    var useCount: Int
    var createdAt: String
    var updatedAt: String

    init(
        id: String = "", name: String = "", command: String = "", description: String = "",
        category: String = "", autoExecute: Bool = true, pinned: Bool = false,
        useCount: Int = 0, createdAt: String = "", updatedAt: String = ""
    ) {
        self.id = id; self.name = name; self.command = command; self.description = description
        self.category = category; self.autoExecute = autoExecute; self.pinned = pinned
        self.useCount = useCount; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, command, description, category, autoExecute, pinned, useCount, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id); name = c.decodeString(.name); command = c.decodeString(.command)
        description = c.decodeString(.description); category = c.decodeString(.category)
        autoExecute = c.decodeBool(.autoExecute); pinned = c.decodeBool(.pinned)
        useCount = c.decodeInt(.useCount); createdAt = c.decodeString(.createdAt)
        updatedAt = c.decodeString(.updatedAt)
    }
}

struct BuiltinTemplate: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var presetId: String
    var name: String
    var category: String
    var description: String
    var safetyNote: String
    var command: String

    init(
        id: String = "", presetId: String = "", name: String = "", category: String = "",
        description: String = "", safetyNote: String = "", command: String = ""
    ) {
        self.id = id; self.presetId = presetId; self.name = name; self.category = category
        self.description = description; self.safetyNote = safetyNote; self.command = command
    }

    enum CodingKeys: String, CodingKey { case id, presetId, name, category, description, safetyNote, command }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id); presetId = c.decodeString(.presetId); name = c.decodeString(.name)
        category = c.decodeString(.category); description = c.decodeString(.description)
        safetyNote = c.decodeString(.safetyNote); command = c.decodeString(.command)
    }
}

struct PresetLoadResult: Codable, Equatable, Hashable, Sendable {
    var added: Int
    var skipped: Int
    var templates: [BuiltinTemplate]

    enum CodingKeys: String, CodingKey { case added, skipped, templates }

    init(added: Int = 0, skipped: Int = 0, templates: [BuiltinTemplate] = []) {
        self.added = added; self.skipped = skipped; self.templates = templates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        added = c.decodeInt(.added); skipped = c.decodeInt(.skipped)
        templates = c.decodeArray(.templates)
    }
}

struct CommandRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var command: String
    var serverId: String
    var serverName: String
    var sessionId: String
    var executedAt: String

    enum CodingKeys: String, CodingKey { case id, command, serverId, serverName, sessionId, executedAt }

    init(id: String = "", command: String = "", serverId: String = "", serverName: String = "", sessionId: String = "", executedAt: String = "") {
        self.id = id; self.command = command; self.serverId = serverId
        self.serverName = serverName; self.sessionId = sessionId; self.executedAt = executedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeString(.id); command = c.decodeString(.command)
        serverId = c.decodeString(.serverId); serverName = c.decodeString(.serverName)
        sessionId = c.decodeString(.sessionId); executedAt = c.decodeString(.executedAt)
    }
}

struct AppSettings: Codable, Equatable, Hashable, Sendable {
    var theme: String
    var autocompleteEnabled: Bool
    var autocompleteFromHistory: Bool
    var autoOpenSftp: Bool
    var terminalFontFamily: String
    var terminalFontSize: Int
    var defaultKeepAliveSeconds: Int
    var maxHistoryEntries: Int
    var recordCommands: Bool
    var monitorBarEnabled: Bool
    var sftpFollowTerminal: Bool
    var pasteGuardEnabled: Bool
    var keywordHighlightEnabled: Bool
    var autoSwitchEnglishIme: Bool
    var checkUpdatesOnStartup: Bool
    var syncRelayUrl: String
    var appProxyEnabled: Bool
    var appProxyType: String
    var appProxyHost: String
    var appProxyPort: Int
    var appProxyUsername: String
    var appProxyPassword: String

    init(
        theme: String = "dark",
        autocompleteEnabled: Bool = true, autocompleteFromHistory: Bool = true, autoOpenSftp: Bool = false,
        terminalFontFamily: String = "Menlo, SF Mono, PingFang SC, monospace", terminalFontSize: Int = 14,
        defaultKeepAliveSeconds: Int = 30, maxHistoryEntries: Int = 2000, recordCommands: Bool = true,
        monitorBarEnabled: Bool = true, sftpFollowTerminal: Bool = true, pasteGuardEnabled: Bool = true,
        keywordHighlightEnabled: Bool = true, autoSwitchEnglishIme: Bool = false,
        checkUpdatesOnStartup: Bool = true, syncRelayUrl: String = "",
        appProxyEnabled: Bool = false, appProxyType: String = "http",
        appProxyHost: String = "", appProxyPort: Int = 0,
        appProxyUsername: String = "", appProxyPassword: String = ""
    ) {
        self.theme = AgSkin.from(theme).rawValue
        self.autocompleteEnabled = autocompleteEnabled; self.autocompleteFromHistory = autocompleteFromHistory
        self.autoOpenSftp = autoOpenSftp; self.terminalFontFamily = terminalFontFamily
        self.terminalFontSize = terminalFontSize; self.defaultKeepAliveSeconds = defaultKeepAliveSeconds
        self.maxHistoryEntries = maxHistoryEntries; self.recordCommands = recordCommands
        self.monitorBarEnabled = monitorBarEnabled; self.sftpFollowTerminal = sftpFollowTerminal
        self.pasteGuardEnabled = pasteGuardEnabled; self.keywordHighlightEnabled = keywordHighlightEnabled
        self.autoSwitchEnglishIme = autoSwitchEnglishIme; self.checkUpdatesOnStartup = checkUpdatesOnStartup
        self.syncRelayUrl = syncRelayUrl
        self.appProxyEnabled = appProxyEnabled
        self.appProxyType = appProxyType
        self.appProxyHost = appProxyHost
        self.appProxyPort = appProxyPort
        self.appProxyUsername = appProxyUsername
        self.appProxyPassword = appProxyPassword
    }

    enum CodingKeys: String, CodingKey {
        case theme
        case autocompleteEnabled, autocompleteFromHistory, autoOpenSftp, terminalFontFamily
        case terminalFontSize, defaultKeepAliveSeconds, maxHistoryEntries, recordCommands
        case monitorBarEnabled, sftpFollowTerminal, pasteGuardEnabled, keywordHighlightEnabled
        case autoSwitchEnglishIme, checkUpdatesOnStartup, syncRelayUrl
        case appProxyEnabled, appProxyType, appProxyHost, appProxyPort, appProxyUsername, appProxyPassword
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = AgSkin.from(c.decodeString(.theme, default: "dark")).rawValue
        autocompleteEnabled = c.decodeBool(.autocompleteEnabled, default: true)
        autocompleteFromHistory = c.decodeBool(.autocompleteFromHistory, default: true)
        autoOpenSftp = c.decodeBool(.autoOpenSftp, default: false)
        terminalFontFamily = c.decodeString(.terminalFontFamily, default: "Menlo, SF Mono, PingFang SC, monospace")
        terminalFontSize = min(22, max(10, c.decodeInt(.terminalFontSize, default: 14)))
        defaultKeepAliveSeconds = c.decodeInt(.defaultKeepAliveSeconds, default: 30)
        maxHistoryEntries = c.decodeInt(.maxHistoryEntries, default: 2000)
        recordCommands = c.decodeBool(.recordCommands, default: true)
        monitorBarEnabled = c.decodeBool(.monitorBarEnabled, default: true)
        sftpFollowTerminal = c.decodeBool(.sftpFollowTerminal, default: true)
        pasteGuardEnabled = c.decodeBool(.pasteGuardEnabled, default: true)
        keywordHighlightEnabled = c.decodeBool(.keywordHighlightEnabled, default: true)
        autoSwitchEnglishIme = c.decodeBool(.autoSwitchEnglishIme, default: false)
        checkUpdatesOnStartup = c.decodeBool(.checkUpdatesOnStartup, default: true)
        syncRelayUrl = c.decodeString(.syncRelayUrl)
        appProxyEnabled = c.decodeBool(.appProxyEnabled, default: false)
        let rawProxyType = c.decodeString(.appProxyType, default: "http").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        appProxyType = (rawProxyType == "socks5") ? "socks5" : "http"
        appProxyHost = c.decodeString(.appProxyHost)
        appProxyPort = max(0, min(65535, c.decodeInt(.appProxyPort, default: 0)))
        appProxyUsername = c.decodeString(.appProxyUsername)
        appProxyPassword = c.decodeString(.appProxyPassword)
    }
}

struct UpdateCheckResult: Codable, Equatable, Hashable, Sendable {
    var currentVersion: String
    var latestVersion: String
    var hasUpdate: Bool
    var releaseUrl: String
    var downloadUrl: String
    var releaseNotes: String
    var publishedAt: String

    init(
        currentVersion: String = "", latestVersion: String = "", hasUpdate: Bool = false,
        releaseUrl: String = "", downloadUrl: String = "", releaseNotes: String = "", publishedAt: String = ""
    ) {
        self.currentVersion = currentVersion; self.latestVersion = latestVersion; self.hasUpdate = hasUpdate
        self.releaseUrl = releaseUrl; self.downloadUrl = downloadUrl
        self.releaseNotes = releaseNotes; self.publishedAt = publishedAt
    }

    enum CodingKeys: String, CodingKey {
        case currentVersion, latestVersion, hasUpdate, releaseUrl, downloadUrl, releaseNotes, publishedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currentVersion = c.decodeString(.currentVersion); latestVersion = c.decodeString(.latestVersion)
        hasUpdate = c.decodeBool(.hasUpdate); releaseUrl = c.decodeString(.releaseUrl)
        downloadUrl = c.decodeString(.downloadUrl); releaseNotes = c.decodeString(.releaseNotes)
        publishedAt = c.decodeString(.publishedAt)
    }
}
