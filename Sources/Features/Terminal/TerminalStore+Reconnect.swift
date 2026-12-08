import Foundation

extension TerminalStore {
    func reconnect(sessionId: String) async {
        guard let existingIdx = sessions.firstIndex(where: { $0.sessionId == sessionId }) else { return }
        let oldSession = sessions[existingIdx]
        let existingController = terminalControllers[sessionId]
        let (rows, cols) = existingController?.screenSize() ?? (24, 80)
        sessions[existingIdx].status = "reconnecting"
        resizeTasks.removeValue(forKey: sessionId)?.cancel()

        do {
            let _: Bool? = try? await core.call("disconnectSession", ["sessionId": sessionId])
            let info: SessionInfo = try await core.call(
                "connectServer",
                ConnectPayload(serverId: oldSession.serverId, cols: max(10, cols), rows: max(5, rows))
            )
            guard !lock.isLocked, sessions.contains(where: { $0.sessionId == sessionId }) else {
                let _: Bool? = try? await core.call("disconnectSession", ["sessionId": info.sessionId])
                return
            }
            let coreBridge = self.core
            let bcast = self.broadcastBox
            let newSid = info.sessionId
            let tmuxAuto = hosts.servers.first(where: { $0.id == oldSession.serverId })?.tmuxAutoAttach ?? false
            let ctrl = existingController ?? makeTerminalController(sessionId: newSid, cols: cols, rows: rows, tmuxAutoAttach: tmuxAuto)
            if existingController != nil {
                ctrl.resetForReconnect(notice: "\r\n--- 已重新连接 ---\r\n")
            }
            ctrl.rebindSession(
                newSessionId: newSid,
                tmuxAutoAttach: tmuxAuto,
                onSendData: { data in coreBridge.writeInput(sessionId: newSid, data: data) },
                onCwdDetected: { [weak self] path in
                    Task { @MainActor [weak self] in self?.handleOsc7CwdDetected(sessionId: newSid, path: path) }
                },
                onInputLineChanged: { [weak self] line in
                    Task { @MainActor [weak self] in self?.handleInputLine(line, sessionId: newSid) }
                },
                onUserInput: { data in bcast.dispatch(fromSessionId: newSid, data: data, core: coreBridge) }
            )

            if newSid != sessionId {
                controllerRegistry.remove(for: sessionId)
                terminalControllers.removeValue(forKey: sessionId)
                sessionMetrics.removeValue(forKey: sessionId)
                sessionCwds.removeValue(forKey: sessionId)
                composePromptsBySession.removeValue(forKey: sessionId)
                composeProgressBySession.removeValue(forKey: sessionId)
                setipPromptsBySession.removeValue(forKey: sessionId)
                dismissedSetipSessions.remove(sessionId)
                pushingSetipSessions.remove(sessionId)
                remoteProxyBySession.removeValue(forKey: sessionId)
                togglingProxySessions.remove(sessionId)
                systemUpdatingSessions.remove(sessionId)
                proxyDownloadProgressBySession.removeValue(forKey: sessionId)
                proxyDownloadingSessions.remove(sessionId)
                dismissedComposeDirs = dismissedComposeDirs.filter { !$0.hasPrefix("\(sessionId)|") }
                sessions.removeAll { $0.sessionId == sessionId }
            }
            controllerRegistry.set(ctrl, for: newSid)
            terminalControllers[newSid] = ctrl

            let existingIdx = sessions.firstIndex(where: { $0.sessionId == newSid })
            let existingLive = existingIdx.flatMap { idx -> SessionInfo? in
                // If newSid == sessionId and sessions[idx].status is still "reconnecting", don't preserve "reconnecting" over rpcInfo!
                let cur = sessions[idx]
                if newSid == sessionId && cur.status == "reconnecting" { return nil }
                return cur
            }
            let (mergedInfo, resolvedCwd) = Self.mergeReturnedSessionInfo(
                rpcInfo: info,
                existingLive: existingLive,
                preferredInitialDir: info.homeDir,
                recordedCwd: sessionCwds[newSid]
            )
            sessionCwds[newSid] = resolvedCwd
            if let idx = existingIdx {
                sessions[idx] = mergedInfo
            } else {
                sessions.append(mergedInfo)
            }
            activeSessionId = newSid
            if settings.autoOpenSftp { pendingAutoOpenSftpSessionId = newSid }
            Task { _ = try? await sessionProxyGetStatus(sessionId: newSid) }
            await settingsStore.refreshSSHCache()
            await hosts.refresh()
            toast.show("已重新连接")
        } catch {
            if let idx = sessions.firstIndex(where: { $0.sessionId == sessionId }) {
                sessions[idx].status = "disconnected"
                sessions[idx].error = error.localizedDescription
            }
            toast.show(error.localizedDescription, isError: true)
        }
    }
}
