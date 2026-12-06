import Foundation

private struct SFTPPathPayload: Codable, Sendable { let sessionId: String; let remotePath: String }
private struct SFTPRenamePayload: Codable, Sendable { let sessionId: String; let oldPath: String; let newPath: String }
private struct SFTPChmodPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let modeOctal: String }
private struct SFTPWriteTextPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let content: String }
private struct SFTPUploadPayload: Codable, Sendable { let sessionId: String; let localPaths: [String]; let remoteDir: String }
private struct SFTPDownloadPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let localDestPath: String }
private struct SFTPCompressPayload: Codable, Sendable { let sessionId: String; let remoteDir: String; let names: [String]; let format: String }
private struct SyncStartFlowPayload: Codable, Sendable { let mode: Int; let includeRelay: Bool }
private struct SyncSASConfirmPayload: Codable, Sendable { let sessionId: String; let approved: Bool }

extension AppViewModel {
    // MARK: - SFTP

    func sftpList(sessionId: String, path: String) async throws -> SFTPListResult {
        try await core.call("sftpList", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    func sftpMkdir(sessionId: String, path: String) async throws {
        let _: Bool = try await core.call("sftpMkdir", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    func sftpRename(sessionId: String, oldPath: String, newPath: String) async throws {
        let _: Bool = try await core.call(
            "sftpRename",
            SFTPRenamePayload(sessionId: sessionId, oldPath: oldPath, newPath: newPath)
        )
    }

    func sftpDelete(sessionId: String, path: String) async throws {
        let _: Bool = try await core.call("sftpDelete", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    func sftpChmod(sessionId: String, path: String, modeOctal: String) async throws {
        let _: Bool = try await core.call(
            "sftpChmod",
            SFTPChmodPayload(sessionId: sessionId, remotePath: path, modeOctal: modeOctal)
        )
    }

    func sftpAlignPermissions(sessionId: String, path: String) async throws -> String {
        try await core.call("sftpAlignPermissions", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    func sftpReadText(sessionId: String, path: String) async throws -> RemoteFileContent {
        try await core.call("sftpReadTextFile", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    func sftpWriteText(sessionId: String, path: String, content: String) async throws {
        let _: Bool = try await core.call(
            "sftpWriteTextFile",
            SFTPWriteTextPayload(sessionId: sessionId, remotePath: path, content: content)
        )
    }

    func sftpUploadURLs(sessionId: String, urls: [URL], remoteDir: String) async throws -> Int {
        guard !urls.isEmpty else { return 0 }
        let fm = FileManager.default
        let stageDir = sandboxTempDir.appendingPathComponent("upload-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: stageDir)
        }

        let stagedPaths: [String] = try await Task.detached(priority: .userInitiated) {
            var paths: [String] = []
            for sourceURL in urls {
                let scoped = sourceURL.startAccessingSecurityScopedResource()
                defer {
                    if scoped { sourceURL.stopAccessingSecurityScopedResource() }
                }
                let rawName = sourceURL.lastPathComponent
                let safeName = rawName.isEmpty ? UUID().uuidString : rawName
                var destURL = stageDir.appendingPathComponent(safeName)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    destURL = stageDir.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(safeName)")
                }
                var coordError: NSError?
                var copyErr: Error?
                let coordinator = NSFileCoordinator()
                coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordError) { coordinatedURL in
                    do {
                        try FileManager.default.copyItem(at: coordinatedURL, to: destURL)
                    } catch {
                        copyErr = error
                    }
                }
                if let err = copyErr ?? coordError {
                    throw err
                }
                paths.append(destURL.path)
            }
            return paths
        }.value

        let uploadedCount: Int = try await core.call(
            "sftpUploadFiles",
            SFTPUploadPayload(sessionId: sessionId, localPaths: stagedPaths, remoteDir: remoteDir)
        )
        return uploadedCount
    }

    func sftpDownloadToTemp(sessionId: String, entry: SFTPFileEntry) async throws -> URL {
        let fm = FileManager.default
        let exportDir = sandboxTempDir.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let baseName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "download"
            : entry.name.replacingOccurrences(of: "/", with: "_")

        do {
            if entry.isDir {
                let archiveDest = exportDir.appendingPathComponent("\(baseName).tar.gz")
                let savedPath: String = try await core.call(
                    "sftpDownloadFolderArchive",
                    SFTPDownloadPayload(sessionId: sessionId, remotePath: entry.path, localDestPath: archiveDest.path)
                )
                return savedPath.isEmpty ? archiveDest : URL(fileURLWithPath: savedPath)
            } else {
                let fileDest = exportDir.appendingPathComponent(baseName)
                let savedPath: String = try await core.call(
                    "sftpDownloadFile",
                    SFTPDownloadPayload(sessionId: sessionId, remotePath: entry.path, localDestPath: fileDest.path)
                )
                return savedPath.isEmpty ? fileDest : URL(fileURLWithPath: savedPath)
            }
        } catch {
            try? fm.removeItem(at: exportDir)
            throw error
        }
    }

    func sftpCompress(sessionId: String, remoteDir: String, names: [String], format: String) async throws -> String {
        try await core.call(
            "sftpCompress",
            SFTPCompressPayload(sessionId: sessionId, remoteDir: remoteDir, names: names, format: format)
        )
    }

    func sftpExtract(sessionId: String, path: String) async throws -> String {
        try await core.call("sftpExtractArchive", SFTPPathPayload(sessionId: sessionId, remotePath: path))
    }

    // MARK: - Multi-Device Sync

    func refreshSync() async {
        let seq = syncInboxSeq
        let epoch = loadEpoch
        if let ov: SyncOverview = try? await core.callEmpty("getSyncOverview"), !lockState.locked, loadEpoch == epoch {
            syncOverview = ov
        }
        if let inbox: [SyncInboxItem] = try? await core.callEmpty("listSyncInbox"),
           !lockState.locked, loadEpoch == epoch, syncInboxSeq == seq {
            syncInbox = inbox
        }
    }

    func refreshSyncInboxQuietly() async {
        let seq = syncInboxSeq
        let epoch = loadEpoch
        if let inbox: [SyncInboxItem] = try? await core.callEmpty("listSyncInbox"),
           !lockState.locked, loadEpoch == epoch, syncInboxSeq == seq {
            syncInbox = inbox
        }
    }

    func saveCustomRelay(_ uri: String) async -> Bool {
        let trimmed = SyncInputNormalizer.normalize(uri)
        guard !trimmed.isEmpty else {
            showToast("请输入中继配置地址", isError: true)
            return false
        }
        do {
            let relay: SyncRelayStatus = try await core.call("setCustomSyncRelay", ["rawUri": trimmed])
            syncOverview.relay = relay
            syncPingInfo = nil
            syncInboxSeq &+= 1
            syncInbox = []
            await refreshSync()
            showToast("已保存自定义中继")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            showToast(relay.officialUnlocked ? "已恢复官方默认中继" : "已清除自定义中继")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    func unlockOfficialRelay(_ code: String) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("口令错误", isError: true)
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
            showToast("已启用官方默认中继")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
        }
    }

    func saveDeviceLabel(_ label: String) async -> Bool {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入本机名称", isError: true)
            return false
        }
        do {
            let _: Bool = try await core.call("setSyncDeviceLabel", ["label": trimmed])
            syncOverview.localDeviceLabel = trimmed
            showToast("已更新本机名称")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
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
                    showToast(res.message.isEmpty ? "当前中继不支持离线暂存，请改用直传" : res.message, isError: true)
                }
            } else {
                showToast(res.message.isEmpty ? "已发送" : res.message)
            }
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    func revokePairedDevice(_ deviceId: String) async {
        do {
            let _: Bool = try await core.call("revokeSyncDevice", ["deviceId": deviceId])
            await refreshSync()
            showToast("已解除配对")
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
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
            await refreshAll()
            let total = summary.serversAdded + summary.serversUpdated
                + summary.keysAdded + summary.keysUpdated
                + summary.shortcutsAdded + summary.shortcutsUpdated
                + summary.templatesAdded + summary.templatesUpdated
            showToast(total > 0 ? "导入完成" : "配置已同步")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            await refreshAll()
            let total = summary.serversAdded + summary.serversUpdated
                + summary.keysAdded + summary.keysUpdated
                + summary.shortcutsAdded + summary.shortcutsUpdated
                + summary.templatesAdded + summary.templatesUpdated
            showToast(total > 0 ? "导入完成" : "配置已同步")
            return true
        } catch {
            showToast(error.localizedDescription, isError: true)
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
            showToast(error.localizedDescription, isError: true)
        }
    }
}
