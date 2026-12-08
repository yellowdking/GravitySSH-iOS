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
    let cwd: String?
    let dir: String?
    let session: SessionInfo?
    let progress: TransferProgress?
    let items: [SyncInboxItem]?
    let status: SyncFlowStatus?
    let serverId: String?
    let tunnel: TunnelView?
    let setipPrompt: SetipSyncPromptEvent?
    let composePrompt: ComposeUpdatePrompt?
    let composeProgress: ComposeUpdateProgressEvent?
    let remoteProxy: RemoteProxyStatus?
    let proxyDownload: ProxyDownloadProgressEvent?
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
    let stateLock = NSLock()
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
    let stub = GravityCoreStubState()
    #endif

    private init() {}

    func initialize(
        dataDir: String,
        tempDir: String,
        deviceName: String,
        appVersion: String,
        deviceKeyHex: String
    ) async throws -> VaultLockState {
        try await withCheckedThrowingContinuation { continuation in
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

    // MARK: - v2.5.0 Session Proxy & Proxy Download RPCs

    private struct SessionProxyStatusPayload: Codable, Sendable {
        let sessionId: String
    }

    private struct SessionProxySetEnabledPayload: Codable, Sendable {
        let sessionId: String
        let enabled: Bool
        let injectEnv: Bool
    }

    private struct SessionProxySystemUpdatePayload: Codable, Sendable {
        let sessionId: String
        let mode: String
    }

    func sessionProxyGetStatus(sessionId: String) async throws -> RemoteProxyStatus {
        try await call("sessionProxyGetStatus", SessionProxyStatusPayload(sessionId: sessionId))
    }

    func sessionProxySetEnabled(sessionId: String, enabled: Bool, injectEnv: Bool = true) async throws -> RemoteProxyStatus {
        try await call(
            "sessionProxySetEnabled",
            SessionProxySetEnabledPayload(sessionId: sessionId, enabled: enabled, injectEnv: injectEnv)
        )
    }

    func sessionProxySystemUpdate(sessionId: String, mode: String) async throws -> RemoteProxyStatus {
        try await call(
            "sessionProxySystemUpdate",
            SessionProxySystemUpdatePayload(sessionId: sessionId, mode: mode)
        )
    }

    func sessionProxyDownload(_ req: ProxyDownloadRequest) async throws -> ProxyDownloadResult {
        try await call("sessionProxyDownload", req)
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

    func writeBroadcastInput(sessionIds: [String], data: Data) {
        guard !sessionIds.isEmpty, !data.isEmpty else { return }
        writeQueue.async {
            #if canImport(GravityCore)
            let byteLen = Int32(clamping: data.count)
            data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                let charPtr = UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: CChar.self))
                for sid in sessionIds where !sid.isEmpty {
                    Self.withCStringPointer(sid) { sidPtr in
                        _ = GravityCoreWriteInput(sidPtr, charPtr, byteLen)
                    }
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
        if eventLoopActive { stateLock.unlock(); return }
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
                    if b0 == 0 || (b0 == 0x5B && rawPtr[1] == 0x5D && rawPtr[2] == 0) { return nil }
                    let len = Int(strlen(UnsafePointer(rawPtr)))
                    if len == 4 && b0 == 0x6E && rawPtr[1] == 0x75 && rawPtr[2] == 0x6C && rawPtr[3] == 0x6C { return nil }
                    return Data(bytes: rawPtr, count: len)
                }()
                guard let jsonData,
                      let envelopes = try? decoder.decode([CoreEventEnvelope].self, from: jsonData) else { continue }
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
                            guard let ret = GravityCoreInit(dataPtr, tempPtr, devPtr, verPtr, keyPtr) else { return nil }
                            defer { GravityCoreFree(ret) }
                            return String(cString: ret)
                        }
                    }
                }
            }
        }
        guard let rawJSON else { throw GravityCoreError.invalidResponse }
        return try Self.decodeEnvelope(rawJSON)
        #else
        stateLock.lock()
        stub.resetForInit(dataDir: dataDir)
        let st = stub.lockState
        stateLock.unlock()
        return st
        #endif
    }

    private func invokeRawJSON(method: String, payloadJSON: String) throws -> String {
        #if canImport(GravityCore)
        let rawJSON: String? = Self.withCStringPointer(method) { methodPtr in
            Self.withCStringPointer(payloadJSON) { payloadPtr in
                guard let ret = GravityCoreCallJSON(methodPtr, payloadPtr) else { return nil }
                defer { GravityCoreFree(ret) }
                return String(cString: ret)
            }
        }
        guard let rawJSON else { throw GravityCoreError.invalidResponse }
        return rawJSON
        #else
        return try invokeStubJSON(method: method, payloadJSON: payloadJSON)
        #endif
    }

    private static func decodeEnvelope<T: Decodable>(_ rawJSON: String) throws -> T {
        guard let rawData = rawJSON.data(using: .utf8) else { throw GravityCoreError.invalidResponse }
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
        if let value = env.data { return value }
        for fallback in ["[]", "{}", "\"\"", "false", "0"] {
            if let fallbackData = fallback.data(using: .utf8),
               let value = try? decoder.decode(T.self, from: fallbackData) {
                return value
            }
        }
        throw GravityCoreError.invalidResponse
    }

    private static func withCStringPointer<R>(_ string: String, _ body: (UnsafeMutablePointer<CChar>) -> R) -> R {
        string.withCString { cPtr in body(UnsafeMutablePointer(mutating: cPtr)) }
    }
}
