import SwiftUI

struct SftpPeerTransferSheet: View {
    @EnvironmentObject private var hosts: HostsStore
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var sftp: SftpStore
    @EnvironmentObject private var toast: ToastCenter
    @Environment(\.dismiss) private var dismiss

    let srcSession: SessionInfo
    let entry: SFTPFileEntry

    @State private var selectedServerId: String = ""
    @State private var dstDir: String = "/tmp"
    @State private var isTransferring = false
    @State private var errorMessage: String?

    private var candidateServers: [ServerView] {
        hosts.servers.filter { $0.id != srcSession.serverId }
    }

    static func defaultDestinationDir(
        for server: ServerView?,
        srcSessionId: String,
        sessions: [SessionInfo],
        sessionCwds: [String: String]
    ) -> String {
        guard let server else { return "/tmp" }
        if let activeSess = sessions.first(where: { $0.serverId == server.id && $0.isConnected && $0.sessionId != srcSessionId }) {
            let liveCwd = (sessionCwds[activeSess.sessionId] ?? activeSess.currentDir).trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveCwd.isEmpty { return liveCwd }
        }
        let configured = server.defaultRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return configured.isEmpty ? "/tmp" : configured
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("目标主机")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(AgPalette.textSecondary)

                        if candidateServers.isEmpty {
                            Text("暂无可选主机")
                                .font(.system(size: 13))
                                .foregroundColor(AgPalette.textMuted)
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(candidateServers) { srv in
                                        AgChip(
                                            title: srv.name.isEmpty ? srv.host : srv.name,
                                            selected: selectedServerId == srv.id
                                        ) {
                                            selectedServerId = srv.id
                                            dstDir = Self.defaultDestinationDir(
                                                for: srv,
                                                srcSessionId: srcSession.sessionId,
                                                sessions: terminal.sessions,
                                                sessionCwds: terminal.sessionCwds
                                            )
                                            errorMessage = nil
                                        }
                                    }
                                }
                            }
                        }
                    }

                    AgTextField(
                        label: "目标目录",
                        placeholder: "/tmp",
                        text: $dstDir,
                        monospaced: true,
                        keyboard: .URL
                    )

                    if let errorMessage, !errorMessage.isEmpty {
                        AgBanner(text: errorMessage, color: AgPalette.red)
                    }

                    if isTransferring {
                        HStack(spacing: 10) {
                            AgPrimaryButton(title: "传输", icon: "arrow.left.arrow.right", isLoading: true) {}
                                .disabled(true)
                            AgSecondaryButton(title: "取消传输", tint: AgPalette.red) {
                                Task { await sftp.cancelTransfer(sessionId: srcSession.sessionId) }
                            }
                        }
                    } else {
                        AgPrimaryButton(title: "传输", icon: "arrow.left.arrow.right", isLoading: false) {
                            submit()
                        }
                        .disabled(candidateServers.isEmpty)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("跨机传输 · \(entry.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if isTransferring {
                        Button("取消传输") {
                            Task { await sftp.cancelTransfer(sessionId: srcSession.sessionId) }
                        }
                        .foregroundColor(AgPalette.red)
                    } else {
                        Button("取消") { dismiss() }
                            .foregroundColor(AgPalette.textSecondary)
                    }
                }
            }
            .onAppear {
                if selectedServerId.isEmpty, let first = candidateServers.first {
                    selectedServerId = first.id
                    dstDir = Self.defaultDestinationDir(
                        for: first,
                        srcSessionId: srcSession.sessionId,
                        sessions: terminal.sessions,
                        sessionCwds: terminal.sessionCwds
                    )
                }
            }
        }
        .interactiveDismissDisabled(isTransferring)
        .presentationDetents([.height(330), .medium])
    }

    private func submit() {
        guard !isTransferring else { return }
        AgKeyboard.dismiss()
        let srvId = selectedServerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !srvId.isEmpty else {
            errorMessage = "请选择目标主机"
            return
        }
        let cleanDir = dstDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDir.isEmpty else {
            errorMessage = "请输入目标目录"
            return
        }

        let liveDstSid = terminal.sessions.first(where: {
            $0.serverId == srvId && $0.isConnected && $0.sessionId != srcSession.sessionId
        })?.sessionId ?? ""

        isTransferring = true
        errorMessage = nil
        Task {
            do {
                let res = try await sftp.transferToServer(
                    srcSessionId: srcSession.sessionId,
                    srcPaths: [entry.path],
                    dstSessionId: liveDstSid,
                    dstServerId: srvId,
                    dstDir: cleanDir
                )
                isTransferring = false
                toast.show("已传输 \(res.filesTransferred) 项")
                dismiss()
            } catch {
                isTransferring = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
