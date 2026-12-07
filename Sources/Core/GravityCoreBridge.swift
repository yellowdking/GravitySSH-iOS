import Foundation
#if canImport(GravityCore)
@_implementationOnly import GravityCore
#endif

struct EmptyPayload: Codable, Sendable {
    init() {}
}

enum GravityCoreError: LocalizedError {
    case notInitialized
    case bridgeFailure(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notInitialized:
            return "核心尚未初始化"
        case .bridgeFailure(let msg):
            return msg
        case .invalidResponse:
            return "核心返回格式异常"
        }
    }
}

struct CoreRPCEnvelope<T: Decodable>: Decodable {
    let ok: Bool
    let data: T?
    let error: String?
    let errorCode: String?
}

struct CoreEventEnvelope: Decodable, Sendable {
    let type: String
    let sessionId: String?
    let dataB64: String?
    let path: String?
    let session: SessionInfo?
    let progress: TransferProgress?
    let items: [SyncInboxItem]?
    let status: SyncFlowStatus?
    let serverId: String?
}

final class GravityCoreBridge: @unchecked Sendable {
    static let shared = GravityCoreBridge()

    static var isNativeCoreLinked: Bool {
        #if canImport(GravityCore)
        return true
        #else
        return false
        #endif
    }

    private let rpcQueue = DispatchQueue(label: "com.yellowdking.gravityssh.core.rpc", qos: .userInitiated, attributes: .concurrent)
    private let eventQueue = DispatchQueue(label: "com.yellowdking.gravityssh.core.events", qos: .userInteractive)
    private let writeQueue = DispatchQueue(label: "com.yellowdking.gravityssh.core.write", qos: .userInteractive)
    private let stateLock = NSLock()
    private var initialized = false
    private var eventLoopActive = false
    private var _onTerminalData: (@Sendable (String, Data) -> Void)?
    private var _onEvent: (@Sendable (CoreEventEnvelope) -> Void)?

    var onTerminalData: (@Sendable (String, Data) -> Void)? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _onTerminalData }
        set { stateLock.lock(); _onTerminalData = newValue; stateLock.unlock() }
    }

    var onEvent: (@Sendable (CoreEventEnvelope) -> Void)? {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _onEvent }
        set { stateLock.lock(); _onEvent = newValue; stateLock.unlock() }
    }

    #if !canImport(GravityCore)
    private var stubLockState = VaultLockState(locked: false, hasPassword: false, vaultPath: "", schemaVersion: 6)
    private var stubPassword: String = ""
    private var stubSettings = AppSettings()
    private var stubServers: [ServerView] = []
    private var stubKeys: [SSHKeyMeta] = []
    private var stubShortcuts: [CommandShortcut] = []
    private var stubTemplates: [BuiltinTemplate] = []
    private var stubDiagnostics: [DiagnosticEntry] = []
    #endif

    private init() {}

    func initialize(
        dataDir: String,
        tempDir: String,
        deviceName: String,
        appVersion: String,
        deviceKeyHex: String
    ) async throws -> VaultLockState {
        let state: VaultLockState = try await withCheckedThrowingContinuation { continuation in
            rpcQueue.async(flags: .barrier) { [weak self] in
                guard let self else {
                    continuation.resume(throwing: GravityCoreError.notInitialized)
                    return
                }
                do {
                    let result = try self.initializeSync(
                        dataDir: dataDir,
                        tempDir: tempDir,
                        deviceName: deviceName,
                        appVersion: appVersion,
                        deviceKeyHex: deviceKeyHex
                    )
                    self.stateLock.lock()
                    self.initialized = true
                    self.stateLock.unlock()
                    self.startEventLoopIfNeeded()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return state
    }

    func call<Req: Encodable & Sendable, Resp: Decodable & Sendable>(
        _ method: String,
        _ payload: Req
    ) async throws -> Resp {
        let payloadJSON: String
        do {
            let encoded = try JSONEncoder().encode(payload)
            payloadJSON = String(data: encoded, encoding: .utf8) ?? "{}"
        } catch {
            throw GravityCoreError.bridgeFailure("请求编码失败: \(error.localizedDescription)")
        }

        return try await withCheckedThrowingContinuation { continuation in
            rpcQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: GravityCoreError.notInitialized)
                    return
                }
                do {
                    let raw = try self.invokeRawJSON(method: method, payloadJSON: payloadJSON)
                    let decoded: Resp = try Self.decodeEnvelope(raw)
                    continuation.resume(returning: decoded)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func callEmpty<Resp: Decodable & Sendable>(_ method: String) async throws -> Resp {
        try await call(method, EmptyPayload())
    }

    func writeInput(sessionId: String, data: Data) {
        guard !sessionId.isEmpty, !data.isEmpty else { return }
        writeQueue.async {
            #if canImport(GravityCore)
            Self.withCStringPointer(sessionId) { sidPtr in
                let byteLen = Int32(clamping: data.count)
                data.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return }
                    let charPtr = UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: CChar.self))
                    _ = GravityCoreWriteInput(sidPtr, charPtr, byteLen)
                }
            }
            #endif
        }
    }

    func setSuspended(_ suspended: Bool) {
        rpcQueue.async {
            #if canImport(GravityCore)
            GravityCoreSetSuspended(suspended ? 1 : 0)
            #endif
        }
    }

    private func startEventLoopIfNeeded() {
        #if canImport(GravityCore)
        stateLock.lock()
        if eventLoopActive {
            stateLock.unlock()
            return
        }
        eventLoopActive = true
        stateLock.unlock()

        eventQueue.async { [weak self] in
            let decoder = JSONDecoder()
            while let self {
                self.stateLock.lock()
                let active = self.eventLoopActive
                self.stateLock.unlock()
                if !active { break }

                guard let rawPtr = GravityCoreWaitEvents(250, 64) else {
                    Thread.sleep(forTimeInterval: 0.05)
                    continue
                }
                let jsonData: Data? = {
                    defer { GravityCoreFree(rawPtr) }
                    let b0 = rawPtr[0]
                    if b0 == 0 || (b0 == 0x5B && rawPtr[1] == 0x5D && rawPtr[2] == 0) {
                        return nil
                    }
                    let len = Int(strlen(UnsafePointer(rawPtr)))
                    if len == 4 && b0 == 0x6E && rawPtr[1] == 0x75 && rawPtr[2] == 0x6C && rawPtr[3] == 0x6C {
                        return nil
                    }
                    return Data(bytes: rawPtr, count: len)
                }()
                guard let jsonData,
                      let envelopes = try? decoder.decode([CoreEventEnvelope].self, from: jsonData) else {
                    continue
                }
                self.stateLock.lock()
                let termHandler = self._onTerminalData
                let eventHandler = self._onEvent
                self.stateLock.unlock()
                for env in envelopes {
                    if env.type == "terminal:data",
                       let sid = env.sessionId,
                       let b64 = env.dataB64,
                       let bytes = Data(base64Encoded: b64) {
                        termHandler?(sid, bytes)
                    } else {
                        eventHandler?(env)
                    }
                }
            }
        }
        #endif
    }

    private func initializeSync(
        dataDir: String,
        tempDir: String,
        deviceName: String,
        appVersion: String,
        deviceKeyHex: String
    ) throws -> VaultLockState {
        #if canImport(GravityCore)
        let rawJSON: String? = Self.withCStringPointer(dataDir) { dataPtr in
            Self.withCStringPointer(tempDir) { tempPtr in
                Self.withCStringPointer(deviceName) { devPtr in
                    Self.withCStringPointer(appVersion) { verPtr in
                        Self.withCStringPointer(deviceKeyHex) { keyPtr in
                            guard let ret = GravityCoreInit(dataPtr, tempPtr, devPtr, verPtr, keyPtr) else {
                                return nil
                            }
                            defer { GravityCoreFree(ret) }
                            return String(cString: ret)
                        }
                    }
                }
            }
        }
        guard let rawJSON else {
            throw GravityCoreError.invalidResponse
        }
        return try Self.decodeEnvelope(rawJSON)
        #else
        stateLock.lock()
        stubLockState.vaultPath = (dataDir as NSString).appendingPathComponent("gsshconfig/vault.gsv")
        let st = stubLockState
        stateLock.unlock()
        return st
        #endif
    }

    private func invokeRawJSON(method: String, payloadJSON: String) throws -> String {
        #if canImport(GravityCore)
        let rawJSON: String? = Self.withCStringPointer(method) { methodPtr in
            Self.withCStringPointer(payloadJSON) { payloadPtr in
                guard let ret = GravityCoreCallJSON(methodPtr, payloadPtr) else {
                    return nil
                }
                defer { GravityCoreFree(ret) }
                return String(cString: ret)
            }
        }
        guard let rawJSON else {
            throw GravityCoreError.invalidResponse
        }
        return rawJSON
        #else
        return try invokeStubJSON(method: method, payloadJSON: payloadJSON)
        #endif
    }

    private static func decodeEnvelope<T: Decodable>(_ rawJSON: String) throws -> T {
        guard let rawData = rawJSON.data(using: .utf8) else {
            throw GravityCoreError.invalidResponse
        }
        let decoder = JSONDecoder()
        let env: CoreRPCEnvelope<T>
        do {
            env = try decoder.decode(CoreRPCEnvelope<T>.self, from: rawData)
        } catch {
            throw GravityCoreError.bridgeFailure("响应解析失败: \(error.localizedDescription)")
        }
        guard env.ok else {
            let msg = env.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw GravityCoreError.bridgeFailure(msg.isEmpty ? "操作失败" : msg)
        }
        if let value = env.data {
            return value
        }
        for fallback in ["[]", "{}", "\"\"", "false", "0"] {
            if let fallbackData = fallback.data(using: .utf8),
               let value = try? decoder.decode(T.self, from: fallbackData) {
                return value
            }
        }
        throw GravityCoreError.invalidResponse
    }

    private static func withCStringPointer<R>(_ string: String, _ body: (UnsafeMutablePointer<CChar>) -> R) -> R {
        string.withCString { cPtr in
            body(UnsafeMutablePointer(mutating: cPtr))
        }
    }

    #if !canImport(GravityCore)
    private func invokeStubJSON(method: String, payloadJSON: String) throws -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        let pData = Data(payloadJSON.utf8)
        let enc = JSONEncoder()
        func ok<E: Encodable>(_ val: E) throws -> String {
            let d = try enc.encode(val)
            let s = String(data: d, encoding: .utf8) ?? "null"
            return "{\"ok\":true,\"data\":\(s)}"
        }
        switch method {
        case "getVaultLockState":
            return try ok(stubLockState)
        case "unlockVault":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            if stubLockState.hasPassword && dict["password"] != stubPassword {
                return "{\"ok\":false,\"error\":\"主密码错误\"}"
            }
            stubLockState.locked = false
            return try ok(true)
        case "lockVault":
            stubLockState.locked = true
            return try ok(true)
        case "setVaultPassword":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            if stubLockState.hasPassword && dict["currentPassword"] != stubPassword {
                return "{\"ok\":false,\"error\":\"当前主密码错误\"}"
            }
            let next = dict["newPassword"] ?? ""
            stubPassword = next
            stubLockState.hasPassword = !next.isEmpty
            stubLockState.locked = false
            return try ok(true)
        case "resetVaultWithBackup":
            stubPassword = ""
            stubLockState.hasPassword = false
            stubLockState.locked = false
            stubServers.removeAll()
            stubKeys.removeAll()
            return try ok(stubLockState.vaultPath + ".bak")
        case "getSettings":
            return try ok(stubSettings)
        case "saveSettings":
            if let s = try? JSONDecoder().decode(AppSettings.self, from: pData) { stubSettings = s }
            return try ok(stubSettings)
        case "listServers":
            return try ok(stubServers)
        case "saveServer":
            let req = try JSONDecoder().decode(ServerSaveRequest.self, from: pData)
            let id = req.id.isEmpty ? UUID().uuidString : req.id
            let view = ServerView(
                id: id,
                name: req.name,
                group: req.group,
                color: req.color,
                host: req.host,
                port: req.port,
                username: req.username,
                authType: req.authType,
                hasPassword: !req.password.isEmpty || req.keepExistingPassword,
                sshKeyId: req.sshKeyId
            )
            if let idx = stubServers.firstIndex(where: { $0.id == id }) {
                stubServers[idx] = view
            } else {
                stubServers.append(view)
            }
            return try ok(view)
        case "deleteServer":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stubServers.removeAll { $0.id == dict["id"] }
            return try ok(true)
        case "listSSHKeys":
            return try ok(stubKeys)
        case "generateSSHKey":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            let algo = (dict["algorithm"] ?? "ed25519").lowercased()
            let base = algo.contains("rsa") ? "rsa" : "ed25519"
            let rawName = (dict["name"] ?? "").filter { $0 != "\0" && $0 != "\r" && $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
            var finalName = String(rawName.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
            if finalName.isEmpty {
                let used = Set(stubKeys.map { $0.name.lowercased() })
                if !used.contains(base) {
                    finalName = base
                } else {
                    var seq = 2
                    while used.contains("\(base)-\(seq)") { seq += 1 }
                    finalName = "\(base)-\(seq)"
                }
            }
            let cmt = (dict["comment"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let meta = SSHKeyMeta(
                id: UUID().uuidString,
                name: finalName,
                keyType: base == "rsa" ? "ssh-rsa" : "ssh-ed25519",
                fingerprint: "SHA256:stub",
                publicKey: base == "rsa" ? "ssh-rsa AAAAB3NzaStub" : "ssh-ed25519 AAAAC3NzaStub",
                hasPassphrase: !(dict["passphrase"] ?? "").isEmpty,
                comment: cmt
            )
            stubKeys.append(meta)
            return try ok(meta)
        case "renameSSHKey":
            let req = try JSONDecoder().decode(RenameKeyPayload.self, from: pData)
            let cleaned = req.name.filter { $0 != "\0" && $0 != "\r" && $0 != "\n" }.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalName = String(cleaned.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
            if finalName.isEmpty {
                return "{\"ok\":false,\"error\":\"密钥名称不能为空\"}"
            }
            guard let idx = stubKeys.firstIndex(where: { $0.id == req.id }) else {
                return "{\"ok\":false,\"error\":\"SSH 密钥不存在\"}"
            }
            stubKeys[idx].name = finalName
            return try ok(stubKeys[idx])
        case "deleteSSHKey":
            let dict = (try? JSONDecoder().decode([String: String].self, from: pData)) ?? [:]
            stubKeys.removeAll { $0.id == dict["id"] }
            return try ok(true)
        case "deploySSHKey":
            let req = try JSONDecoder().decode(DeployKeyPayload.self, from: pData)
            if req.newPort != 0 && !(1...65535).contains(req.newPort) {
                return "{\"ok\":false,\"error\":\"端口无效 (1-65535)\"}"
            }
            let ids = req.serverIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if ids.isEmpty {
                return "{\"ok\":false,\"error\":\"请至少选择一台目标服务器\"}"
            }
            let results = ids.map { sid in
                KeyDeployResult(serverId: sid, serverName: sid, ok: false, message: "服务器配置不存在")
            }
            return try ok(results)
        case "listShortcuts":
            return try ok(stubShortcuts)
        case "listOpsTemplates":
            return try ok(stubTemplates)
        case "getSSHCacheInfo":
            return try ok(SSHCacheInfo())
        case "getSyncOverview":
            return try ok(SyncOverview(localDeviceLabel: "iPhone"))
        case "getDiagnostics":
            let errs = stubDiagnostics.filter { $0.isError }.count
            return try ok(DiagnosticSummary(totalRecorded: stubDiagnostics.count, errorCount: errs, entries: stubDiagnostics))
        case "exportDiagnostics":
            return try ok(stubDiagnostics.map { "\($0.timestamp) \($0.level) \($0.domain)/\($0.stage) \($0.code)" }.joined(separator: "\n"))
        case "clearDiagnostics":
            stubDiagnostics.removeAll(); return try ok(true)
        case "getSchemas":
            return try ok([String]())
        default:
            return "{\"ok\":true,\"data\":null}"
        }
    }
    #endif
}
