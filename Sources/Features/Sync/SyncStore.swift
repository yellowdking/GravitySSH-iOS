import Combine
import Foundation

private struct SyncStartFlowPayload: Codable, Sendable { let mode: Int; let includeRelay: Bool }
private struct SyncSASConfirmPayload: Codable, Sendable { let sessionId: String; let approved: Bool }

@MainActor
final class SyncStore: ObservableObject {
    @Published var syncOverview: SyncOverview = SyncOverview()
    @Published var syncInbox: [SyncInboxItem] = []
    @Published var syncPingInfo: SyncPingInfo? = nil
    @Published var activeSyncFlow: SyncFlowStatus? = nil
    @Published var pendingSyncPreview: SyncReceivePreview? = nil
    @Published var pendingInboxItemForPreview: SyncInboxItem? = nil

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    var syncInboxSeq: UInt64 = 0
    private var unlockTaps = RelayUnlockTapCounter()
    /// Called after imported data changed the vault (preview or inbox apply).
    var onDataImported: (() async -> Void)?

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    /// 7 quick taps reveal the official relay unlock prompt.
    func registerRelayUnlockTap() -> Bool { unlockTaps.registerTap() }
    func resetRelayUnlockTaps() { unlockTaps.reset() }

    func handleInbox(_ items: [SyncInboxItem]) {
        guard !lock.isLocked else { return }
        syncInboxSeq &+= 1
        syncInbox = items
    }

    func handleFlow(_ status: SyncFlowStatus) {
        activeSyncFlow = status
        if let preview = status.preview { pendingSyncPreview = preview }
        if status.state == "completed" { Task { await refreshSync() } }
    }

    func reset() {
        syncInboxSeq &+= 1
        activeSyncFlow = nil; pendingSyncPreview = nil; pendingInboxItemForPreview = nil
        syncInbox.removeAll(); syncOverview = SyncOverview(); syncPingInfo = nil
    }

    func refreshOverview() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let ov: SyncOverview = try? await core.callEmpty("getSyncOverview"),
           !lock.isLocked, lock.loadEpoch == epoch {
            syncOverview = ov
        }
    }

    func refresh() async {
        await refreshSync()
    }

    func refreshSync() async {
        let seq = syncInboxSeq
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        if let ov: SyncOverview = try? await core.callEmpty("getSyncOverview"), !lock.isLocked, lock.loadEpoch == epoch {
            syncOverview = ov
        }
        if let inbox: [SyncInboxItem] = try? await core.callEmpty("listSyncInbox"),
           !lock.isLocked, lock.loadEpoch == epoch, syncInboxSeq == seq {
            syncInbox = inbox
        }
    }

    func refreshSyncInboxQuietly() async {
        let seq = syncInboxSeq
        let epoch = lock.loadEpoch
        if let inbox: [SyncInboxItem] = try? await core.callEmpty("listSyncInbox"),
           !lock.isLocked, lock.loadEpoch == epoch, syncInboxSeq == seq {
            syncInbox = inbox
        }
    }

    func saveCustomRelay(_ uri: String) async -> Bool {
        let trimmed = SyncInputNormalizer.normalize(uri)
        guard !trimmed.isEmpty else {
            toast.show("请输入中继配置地址", isError: true)
            return false
        }
        do {
            let relay: SyncRelayStatus = try await core.call("setCustomSyncRelay", ["rawUri": trimmed])
            syncOverview.relay = relay
            syncPingInfo = nil
            syncInboxSeq &+= 1
            syncInbox = []
            await refreshSync()
            toast.show("已保存自定义中继")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func resetDefaultRelay() async {
        do {
            let relay: SyncRelayStatus = try await core.call("setCustomSyncRelay", ["rawUri": ""])
            syncOverview.relay = relay
            syncPingInfo = nil
            syncInboxSeq &+= 1
            syncInbox = []
            await refreshSync()
            toast.show(relay.officialUnlocked ? "已恢复官方默认中继" : "已清除自定义中继")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    func unlockOfficialRelay(_ code: String) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast.show("口令错误", isError: true)
            return false
        }
        do {
            let relay: SyncRelayStatus = try await core.call("unlockOfficialSyncRelay", ["code": trimmed])
            syncOverview.relay = relay
            syncPingInfo = nil
            syncInboxSeq &+= 1
            syncInbox = []
            await refreshSync()
            let _: Bool? = try? await core.callEmpty("startWatchSyncInbox")
            toast.show("已启用官方默认中继")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func pingRelay(_ rawUri: String = "") async {
        do {
            let clean = SyncInputNormalizer.normalize(rawUri)
            let info: SyncPingInfo = try await core.call("testSyncRelay", ["rawUri": clean])
            syncPingInfo = info
        } catch {
            syncPingInfo = nil
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func saveDeviceLabel(_ label: String) async -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast.show("请输入本机名称", isError: true)
            return false
        }
        do {
            let _: Bool = try await core.call("setSyncDeviceLabel", ["label": trimmed])
            syncOverview.localDeviceLabel = trimmed
            toast.show("已更新本机名称")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func sendToPairedDevice(deviceId: String, mode: String = "auto") async {
        do {
            let res: SyncDirectSendResult = try await core.call(
                "sendSyncToDevice",
                ["deviceId": deviceId, "deliveryMode": mode]
            )
            if res.status == "pipe_offer_ready" && !res.sessionId.isEmpty {
                if activeSyncFlow?.sessionId != res.sessionId {
                    activeSyncFlow = SyncFlowStatus(
                        sessionId: res.sessionId,
                        purpose: "direct",
                        role: "initiator",
                        mode: 0,
                        state: "waiting_peer",
                        pairUri: res.pairUri,
                        roomCode: res.roomCode,
                        expiresAt: res.expiresAt,
                        message: res.message
                    )
                }
            } else if res.status == "suggest_pipe" {
                if mode == "auto" {
                    await sendToPairedDevice(deviceId: deviceId, mode: "pipe")
                } else {
                    toast.show(res.message.isEmpty ? "当前中继不支持离线暂存，请改用直传" : res.message, isError: true)
                }
            } else {
                toast.show(res.message.isEmpty ? "已发送" : res.message)
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func revokePairedDevice(_ deviceId: String) async {
        do {
            let _: Bool = try await core.call("revokeSyncDevice", ["deviceId": deviceId])
            await refreshSync()
            toast.show("已解除配对")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func startDeviceBind(mode: Int, includeRelay: Bool) async {
        do {
            let session: SyncFlowSession = try await core.call(
                "startSyncDeviceBind",
                SyncStartFlowPayload(mode: mode, includeRelay: includeRelay)
            )
            if activeSyncFlow?.sessionId != session.sessionId {
                activeSyncFlow = SyncFlowStatus.fromSession(session)
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func acceptDeviceBind(_ codeOrUri: String) async {
        do {
            let session: SyncFlowSession = try await core.call(
                "acceptSyncDeviceBind",
                ["codeOrUri": SyncInputNormalizer.normalize(codeOrUri)]
            )
            if activeSyncFlow?.sessionId != session.sessionId {
                activeSyncFlow = SyncFlowStatus.fromSession(session)
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func startOneShotSend(mode: Int, includeRelay: Bool) async {
        do {
            let session: SyncFlowSession = try await core.call(
                "startSyncOneShotSend",
                SyncStartFlowPayload(mode: mode, includeRelay: includeRelay)
            )
            if activeSyncFlow?.sessionId != session.sessionId {
                activeSyncFlow = SyncFlowStatus.fromSession(session)
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func startReceive(_ codeOrUri: String) async {
        do {
            let session: SyncFlowSession = try await core.call(
                "startSyncReceive",
                ["codeOrUri": SyncInputNormalizer.normalize(codeOrUri)]
            )
            if activeSyncFlow?.sessionId != session.sessionId {
                activeSyncFlow = SyncFlowStatus.fromSession(session)
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func submitSAS(_ code: String) async {
        guard let sessionId = activeSyncFlow?.sessionId, !sessionId.isEmpty else { return }
        do {
            let _: Bool = try await core.call(
                "submitSyncSASInput",
                ["sessionId": sessionId, "sasCode": code.trimmingCharacters(in: .whitespacesAndNewlines)]
            )
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func confirmSAS(_ approved: Bool) async {
        guard let sessionId = activeSyncFlow?.sessionId, !sessionId.isEmpty else { return }
        do {
            let _: Bool = try await core.call(
                "confirmSyncSAS",
                SyncSASConfirmPayload(sessionId: sessionId, approved: approved)
            )
            if !approved {
                activeSyncFlow = nil
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func cancelSyncFlow() async {
        if let sessionId = activeSyncFlow?.sessionId, !sessionId.isEmpty {
            let _: Bool? = try? await core.call("cancelSyncFlow", ["sessionId": sessionId])
        }
        activeSyncFlow = nil
    }

    func applyPreview(previewId: String, mode: String) async -> Bool {
        do {
            let summary: SyncImportSummary = try await core.call(
                "applySyncReceive",
                ["previewId": previewId, "mode": mode]
            )
            pendingSyncPreview = nil
            activeSyncFlow = nil
            await onDataImported?()
            let total = summary.serversAdded + summary.serversUpdated
                + summary.keysAdded + summary.keysUpdated
                + summary.shortcutsAdded + summary.shortcutsUpdated
                + summary.templatesAdded + summary.templatesUpdated
                + summary.tunnelsAdded + summary.tunnelsUpdated
            toast.show(total > 0 ? "导入完成" : "配置已同步")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func discardPreview() {
        if let previewId = pendingSyncPreview?.previewId, !previewId.isEmpty {
            Task {
                let _: Bool? = try? await core.call("clearSyncPreview", ["previewId": previewId])
            }
        }
        pendingSyncPreview = nil
        pendingInboxItemForPreview = nil
        if activeSyncFlow?.state == "ready_preview" {
            activeSyncFlow = nil
        }
    }

    func openInboxItem(_ item: SyncInboxItem) {
        pendingInboxItemForPreview = item
    }

    func applyInboxItem(itemId: String, mode: String) async -> Bool {
        do {
            let summary: SyncImportSummary = try await core.call(
                "applyInboxSync",
                ["itemId": itemId, "importMode": mode]
            )
            syncInboxSeq &+= 1
            pendingInboxItemForPreview = nil
            await onDataImported?()
            let total = summary.serversAdded + summary.serversUpdated
                + summary.keysAdded + summary.keysUpdated
                + summary.shortcutsAdded + summary.shortcutsUpdated
                + summary.templatesAdded + summary.templatesUpdated
                + summary.tunnelsAdded + summary.tunnelsUpdated
            toast.show(total > 0 ? "导入完成" : "配置已同步")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func dismissInboxItem(_ itemId: String) async {
        do {
            let _: Bool = try await core.call("dismissInboxItem", ["itemId": itemId])
            syncInboxSeq &+= 1
            if pendingInboxItemForPreview?.itemId == itemId {
                pendingInboxItemForPreview = nil
            }
            syncInbox.removeAll { $0.itemId == itemId }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }
}
