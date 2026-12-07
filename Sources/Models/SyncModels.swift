import Foundation

struct SyncRelayStatus: Codable, Equatable, Hashable, Sendable {
    var mode: String
    var officialUnlocked: Bool
    var endpoint: String
    var redactedUri: String
    var relayId: String
    var tlsMode: String
    var spkiPinShort: String
    var certExpiresAt: String
    var certRotateRecommended: Bool

    var displaySummary: String {
        RelayDisplayFormatter.summary(for: self)
    }

    init(
        mode: String = "disabled", officialUnlocked: Bool = false, endpoint: String = "",
        redactedUri: String = "", relayId: String = "", tlsMode: String = "",
        spkiPinShort: String = "", certExpiresAt: String = "", certRotateRecommended: Bool = false
    ) {
        self.mode = mode; self.officialUnlocked = officialUnlocked
        self.endpoint = endpoint; self.redactedUri = redactedUri
        self.relayId = relayId; self.tlsMode = tlsMode; self.spkiPinShort = spkiPinShort
        self.certExpiresAt = certExpiresAt; self.certRotateRecommended = certRotateRecommended
    }

    enum CodingKeys: String, CodingKey {
        case mode, officialUnlocked, endpoint, redactedUri, relayId, tlsMode, spkiPinShort, certExpiresAt, certRotateRecommended
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = c.decodeString(.mode, default: "disabled")
        officialUnlocked = c.decodeBool(.officialUnlocked, default: false)
        endpoint = c.decodeString(.endpoint)
        redactedUri = c.decodeString(.redactedUri)
        relayId = c.decodeString(.relayId)
        tlsMode = c.decodeString(.tlsMode)
        spkiPinShort = c.decodeString(.spkiPinShort)
        certExpiresAt = c.decodeString(.certExpiresAt)
        certRotateRecommended = c.decodeBool(.certRotateRecommended)
    }
}

struct SyncPairedDevice: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { deviceId }
    var deviceId: String
    var label: String
    var platform: String
    var relayId: String
    var issuedAt: Int64
    var pairedAt: Int64

    init(deviceId: String = "", label: String = "", platform: String = "", relayId: String = "", issuedAt: Int64 = 0, pairedAt: Int64 = 0) {
        self.deviceId = deviceId; self.label = label; self.platform = platform
        self.relayId = relayId; self.issuedAt = issuedAt; self.pairedAt = pairedAt
    }

    enum CodingKeys: String, CodingKey { case deviceId, label, platform, relayId, issuedAt, pairedAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = c.decodeString(.deviceId); label = c.decodeString(.label)
        platform = c.decodeString(.platform); relayId = c.decodeString(.relayId)
        issuedAt = c.decodeInt64(.issuedAt); pairedAt = c.decodeInt64(.pairedAt)
    }
}

struct SyncOverview: Codable, Equatable, Hashable, Sendable {
    var localDeviceId: String
    var localDeviceLabel: String
    var relay: SyncRelayStatus
    var pairedDevices: [SyncPairedDevice]
    var serverCount: Int
    var keyCount: Int
    var shortcutCount: Int
    var templateCount: Int
    var tunnelCount: Int

    init(
        localDeviceId: String = "", localDeviceLabel: String = "",
        relay: SyncRelayStatus = SyncRelayStatus(), pairedDevices: [SyncPairedDevice] = [],
        serverCount: Int = 0, keyCount: Int = 0, shortcutCount: Int = 0, templateCount: Int = 0, tunnelCount: Int = 0
    ) {
        self.localDeviceId = localDeviceId; self.localDeviceLabel = localDeviceLabel
        self.relay = relay; self.pairedDevices = pairedDevices
        self.serverCount = serverCount; self.keyCount = keyCount
        self.shortcutCount = shortcutCount; self.templateCount = templateCount
        self.tunnelCount = tunnelCount
    }

    enum CodingKeys: String, CodingKey {
        case localDeviceId, localDeviceLabel, relay, pairedDevices
        case serverCount, keyCount, shortcutCount, templateCount, tunnelCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        localDeviceId = c.decodeString(.localDeviceId)
        localDeviceLabel = c.decodeString(.localDeviceLabel)
        relay = (try? c.decodeIfPresent(SyncRelayStatus.self, forKey: .relay)) ?? SyncRelayStatus()
        pairedDevices = c.decodeArray(.pairedDevices)
        serverCount = c.decodeInt(.serverCount)
        keyCount = c.decodeInt(.keyCount)
        shortcutCount = c.decodeInt(.shortcutCount)
        templateCount = c.decodeInt(.templateCount)
        tunnelCount = c.decodeInt(.tunnelCount)
    }
}

struct SyncPingInfo: Codable, Equatable, Hashable, Sendable {
    var rttMs: Int64
    var profile: String
    var spoolMode: String
    var clockOffsetSec: Int64
    var certExpiresAt: String
    var certRotateRecommended: Bool

    init(rttMs: Int64 = 0, profile: String = "", spoolMode: String = "", clockOffsetSec: Int64 = 0, certExpiresAt: String = "", certRotateRecommended: Bool = false) {
        self.rttMs = rttMs; self.profile = profile; self.spoolMode = spoolMode
        self.clockOffsetSec = clockOffsetSec; self.certExpiresAt = certExpiresAt
        self.certRotateRecommended = certRotateRecommended
    }

    enum CodingKeys: String, CodingKey { case rttMs, profile, spoolMode, clockOffsetSec, certExpiresAt, certRotateRecommended }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rttMs = c.decodeInt64(.rttMs); profile = c.decodeString(.profile)
        spoolMode = c.decodeString(.spoolMode); clockOffsetSec = c.decodeInt64(.clockOffsetSec)
        certExpiresAt = c.decodeString(.certExpiresAt)
        certRotateRecommended = c.decodeBool(.certRotateRecommended)
    }
}

struct SyncInboxItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { itemId }
    var itemId: String
    var msgId: String
    var senderDeviceId: String
    var senderLabel: String
    var senderPlatform: String
    var createdAt: Int64
    var expiresAt: Int64
    var totalBytes: Int64
    var serverCount: Int
    var keyCount: Int
    var shortcutCount: Int
    var templateCount: Int
    var tunnelCount: Int
    var pairingBroken: Bool
    var errorMessage: String

    init(
        itemId: String = "", msgId: String = "", senderDeviceId: String = "", senderLabel: String = "",
        senderPlatform: String = "", createdAt: Int64 = 0, expiresAt: Int64 = 0, totalBytes: Int64 = 0,
        serverCount: Int = 0, keyCount: Int = 0, shortcutCount: Int = 0, templateCount: Int = 0,
        tunnelCount: Int = 0, pairingBroken: Bool = false, errorMessage: String = ""
    ) {
        self.itemId = itemId; self.msgId = msgId; self.senderDeviceId = senderDeviceId
        self.senderLabel = senderLabel; self.senderPlatform = senderPlatform
        self.createdAt = createdAt; self.expiresAt = expiresAt; self.totalBytes = totalBytes
        self.serverCount = serverCount; self.keyCount = keyCount
        self.shortcutCount = shortcutCount; self.templateCount = templateCount
        self.tunnelCount = tunnelCount; self.pairingBroken = pairingBroken; self.errorMessage = errorMessage
    }

    enum CodingKeys: String, CodingKey {
        case itemId, msgId, senderDeviceId, senderLabel, senderPlatform, createdAt, expiresAt
        case totalBytes, serverCount, keyCount, shortcutCount, templateCount, tunnelCount, pairingBroken, errorMessage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = c.decodeString(.itemId); msgId = c.decodeString(.msgId)
        senderDeviceId = c.decodeString(.senderDeviceId); senderLabel = c.decodeString(.senderLabel)
        senderPlatform = c.decodeString(.senderPlatform); createdAt = c.decodeInt64(.createdAt)
        expiresAt = c.decodeInt64(.expiresAt); totalBytes = c.decodeInt64(.totalBytes)
        serverCount = c.decodeInt(.serverCount); keyCount = c.decodeInt(.keyCount)
        shortcutCount = c.decodeInt(.shortcutCount); templateCount = c.decodeInt(.templateCount)
        tunnelCount = c.decodeInt(.tunnelCount)
        pairingBroken = c.decodeBool(.pairingBroken); errorMessage = c.decodeString(.errorMessage)
    }
}

struct SyncDirectSendResult: Codable, Equatable, Hashable, Sendable {
    var status: String
    var msgId: String
    var sessionId: String
    var pairUri: String
    var roomCode: String
    var expiresAt: String
    var message: String

    enum CodingKeys: String, CodingKey { case status, msgId, sessionId, pairUri, roomCode, expiresAt, message }

    init(status: String = "", msgId: String = "", sessionId: String = "", pairUri: String = "", roomCode: String = "", expiresAt: String = "", message: String = "") {
        self.status = status; self.msgId = msgId; self.sessionId = sessionId
        self.pairUri = pairUri; self.roomCode = roomCode; self.expiresAt = expiresAt; self.message = message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.decodeString(.status); msgId = c.decodeString(.msgId); sessionId = c.decodeString(.sessionId)
        pairUri = c.decodeString(.pairUri); roomCode = c.decodeString(.roomCode)
        expiresAt = c.decodeString(.expiresAt); message = c.decodeString(.message)
    }
}

struct SyncFlowSession: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { sessionId }
    var sessionId: String
    var purpose: String
    var role: String
    var mode: Int
    var state: String
    var pairUri: String
    var roomCode: String
    var expiresAt: String
    var serverCount: Int
    var keyCount: Int
    var shortcutCount: Int
    var templateCount: Int
    var tunnelCount: Int

    enum CodingKeys: String, CodingKey {
        case sessionId, purpose, role, mode, state, pairUri, roomCode, expiresAt
        case serverCount, keyCount, shortcutCount, templateCount, tunnelCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId); purpose = c.decodeString(.purpose); role = c.decodeString(.role)
        mode = c.decodeInt(.mode); state = c.decodeString(.state); pairUri = c.decodeString(.pairUri)
        roomCode = c.decodeString(.roomCode); expiresAt = c.decodeString(.expiresAt)
        serverCount = c.decodeInt(.serverCount); keyCount = c.decodeInt(.keyCount)
        shortcutCount = c.decodeInt(.shortcutCount); templateCount = c.decodeInt(.templateCount)
        tunnelCount = c.decodeInt(.tunnelCount)
    }
}

struct SyncReceivePreview: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { previewId }
    var previewId: String
    var schemaVersion: Int
    var exportedAt: String
    var sourcePlatform: String
    var sourceDevice: String
    var serverCount: Int
    var keyCount: Int
    var shortcutCount: Int
    var templateCount: Int
    var tunnelCount: Int

    init(
        previewId: String = "", schemaVersion: Int = 1, exportedAt: String = "",
        sourcePlatform: String = "", sourceDevice: String = "",
        serverCount: Int = 0, keyCount: Int = 0, shortcutCount: Int = 0, templateCount: Int = 0, tunnelCount: Int = 0
    ) {
        self.previewId = previewId; self.schemaVersion = schemaVersion; self.exportedAt = exportedAt
        self.sourcePlatform = sourcePlatform; self.sourceDevice = sourceDevice
        self.serverCount = serverCount; self.keyCount = keyCount
        self.shortcutCount = shortcutCount; self.templateCount = templateCount; self.tunnelCount = tunnelCount
    }

    enum CodingKeys: String, CodingKey {
        case previewId, schemaVersion, exportedAt, sourcePlatform, sourceDevice
        case serverCount, keyCount, shortcutCount, templateCount, tunnelCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        previewId = c.decodeString(.previewId); schemaVersion = c.decodeInt(.schemaVersion, default: 1)
        exportedAt = c.decodeString(.exportedAt); sourcePlatform = c.decodeString(.sourcePlatform)
        sourceDevice = c.decodeString(.sourceDevice); serverCount = c.decodeInt(.serverCount)
        keyCount = c.decodeInt(.keyCount); shortcutCount = c.decodeInt(.shortcutCount)
        templateCount = c.decodeInt(.templateCount); tunnelCount = c.decodeInt(.tunnelCount)
    }
}

struct SyncFlowStatus: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { sessionId }
    var sessionId: String
    var purpose: String
    var role: String
    var mode: Int
    var state: String
    var pairUri: String
    var roomCode: String
    var expiresAt: String
    var sas: String
    var sasAttemptsRemaining: Int
    var bytesDone: Int64
    var bytesTotal: Int64
    var pairedDevice: SyncPairedDevice?
    var preview: SyncReceivePreview?
    var message: String

    init(
        sessionId: String = "", purpose: String = "", role: String = "", mode: Int = 1,
        state: String = "waiting_peer", pairUri: String = "", roomCode: String = "",
        expiresAt: String = "", sas: String = "", sasAttemptsRemaining: Int = 3,
        bytesDone: Int64 = 0, bytesTotal: Int64 = 0, pairedDevice: SyncPairedDevice? = nil,
        preview: SyncReceivePreview? = nil, message: String = ""
    ) {
        self.sessionId = sessionId; self.purpose = purpose; self.role = role; self.mode = mode
        self.state = state; self.pairUri = pairUri; self.roomCode = roomCode; self.expiresAt = expiresAt
        self.sas = sas; self.sasAttemptsRemaining = sasAttemptsRemaining
        self.bytesDone = bytesDone; self.bytesTotal = bytesTotal
        self.pairedDevice = pairedDevice; self.preview = preview; self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case sessionId, purpose, role, mode, state, pairUri, roomCode, expiresAt
        case sas, sasAttemptsRemaining, bytesDone, bytesTotal, pairedDevice, preview, message
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = c.decodeString(.sessionId); purpose = c.decodeString(.purpose)
        role = c.decodeString(.role); mode = c.decodeInt(.mode, default: 1)
        state = c.decodeString(.state); pairUri = c.decodeString(.pairUri)
        roomCode = c.decodeString(.roomCode); expiresAt = c.decodeString(.expiresAt)
        sas = c.decodeString(.sas); sasAttemptsRemaining = c.decodeInt(.sasAttemptsRemaining, default: 3)
        bytesDone = c.decodeInt64(.bytesDone); bytesTotal = c.decodeInt64(.bytesTotal)
        pairedDevice = try? c.decodeIfPresent(SyncPairedDevice.self, forKey: .pairedDevice)
        preview = try? c.decodeIfPresent(SyncReceivePreview.self, forKey: .preview)
        message = c.decodeString(.message)
    }

    var isActiveFlow: Bool {
        ["waiting_peer", "awaiting_sas_input", "awaiting_sas_confirm", "transferring"].contains(state)
    }

    static func fromSession(_ s: SyncFlowSession) -> SyncFlowStatus {
        SyncFlowStatus(
            sessionId: s.sessionId, purpose: s.purpose, role: s.role, mode: s.mode,
            state: s.state, pairUri: s.pairUri, roomCode: s.roomCode, expiresAt: s.expiresAt
        )
    }
}

struct SyncImportSummary: Codable, Equatable, Hashable, Sendable {
    var mode: String
    var serversAdded: Int
    var serversUpdated: Int
    var keysAdded: Int
    var keysUpdated: Int
    var shortcutsAdded: Int
    var shortcutsUpdated: Int
    var templatesAdded: Int
    var templatesUpdated: Int
    var tunnelsAdded: Int
    var tunnelsUpdated: Int

    enum CodingKeys: String, CodingKey {
        case mode, serversAdded, serversUpdated, keysAdded, keysUpdated
        case shortcutsAdded, shortcutsUpdated, templatesAdded, templatesUpdated
        case tunnelsAdded, tunnelsUpdated
    }

    init(
        mode: String = "merge", serversAdded: Int = 0, serversUpdated: Int = 0,
        keysAdded: Int = 0, keysUpdated: Int = 0, shortcutsAdded: Int = 0,
        shortcutsUpdated: Int = 0, templatesAdded: Int = 0, templatesUpdated: Int = 0,
        tunnelsAdded: Int = 0, tunnelsUpdated: Int = 0
    ) {
        self.mode = mode; self.serversAdded = serversAdded; self.serversUpdated = serversUpdated
        self.keysAdded = keysAdded; self.keysUpdated = keysUpdated
        self.shortcutsAdded = shortcutsAdded; self.shortcutsUpdated = shortcutsUpdated
        self.templatesAdded = templatesAdded; self.templatesUpdated = templatesUpdated
        self.tunnelsAdded = tunnelsAdded; self.tunnelsUpdated = tunnelsUpdated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = c.decodeString(.mode); serversAdded = c.decodeInt(.serversAdded)
        serversUpdated = c.decodeInt(.serversUpdated); keysAdded = c.decodeInt(.keysAdded)
        keysUpdated = c.decodeInt(.keysUpdated); shortcutsAdded = c.decodeInt(.shortcutsAdded)
        shortcutsUpdated = c.decodeInt(.shortcutsUpdated); templatesAdded = c.decodeInt(.templatesAdded)
        templatesUpdated = c.decodeInt(.templatesUpdated)
        tunnelsAdded = c.decodeInt(.tunnelsAdded); tunnelsUpdated = c.decodeInt(.tunnelsUpdated)
    }
}


enum SyncInputNormalizer {
    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("synctool://") else {
            return trimmed
        }
        var out = ""
        out.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            if scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" {
                continue
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }
}

struct RelayUnlockTapCounter: Equatable, Sendable {
    private(set) var count: Int = 0
    private(set) var lastTapAt: TimeInterval? = nil

    mutating func reset() {
        count = 0
        lastTapAt = nil
    }

    mutating func registerTap(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime,
        window: TimeInterval = 3.0,
        target: Int = 7
    ) -> Bool {
        let threshold = max(1, target)
        if let prev = lastTapAt, now >= prev, (now - prev) <= window {
            count += 1
        } else {
            count = 1
        }
        lastTapAt = now
        if count >= threshold {
            reset()
            return true
        }
        return false
    }
}
