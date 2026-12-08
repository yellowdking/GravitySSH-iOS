import SwiftUI

struct OpsProxyTabView: View {
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var ops: OpsStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var toast: ToastCenter

    let session: SessionInfo
    let onDismissSheet: () -> Void

    @State private var downloadURL: String = ""
    @State private var destPath: String = ""
    @State private var scriptArgs: String = ""
    @State private var activeSystemMode: String? = nil
    @State private var activeDownloadExecute: Bool? = nil

    private var proxyStatus: RemoteProxyStatus {
        terminal.remoteProxyStatus(for: session.sessionId)
    }

    private var isViaAppProxy: Bool {
        if terminal.remoteProxyBySession[session.sessionId] != nil {
            return proxyStatus.viaAppProxy
        }
        let cfg = settingsStore.settings
        return cfg.appProxyEnabled
            && !cfg.appProxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && cfg.appProxyPort > 0
    }

    private var isTogglingProxy: Bool {
        terminal.togglingProxySessions.contains(session.sessionId)
    }

    private var isSystemUpdating: Bool {
        terminal.systemUpdatingSessions.contains(session.sessionId) || activeSystemMode != nil
    }

    private var isDownloading: Bool {
        terminal.proxyDownloadingSessions.contains(session.sessionId) || activeDownloadExecute != nil
    }

    private var downloadProgress: ProxyDownloadProgressEvent? {
        if let p = ops.proxyDownloadProgressBySession[session.sessionId], !p.done {
            return p
        }
        if let p = terminal.proxyDownloadProgressBySession[session.sessionId], !p.done {
            return p
        }
        return nil
    }

    private var proxyStatusSummary: String {
        let routeLabel = isViaAppProxy ? "全局代理" : "本机直连"
        if proxyStatus.enabled && proxyStatus.listenPort > 0 {
            return "127.0.0.1:\(proxyStatus.listenPort) · \(routeLabel)"
        }
        return routeLabel
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                sessionProxyCard
                systemUpdateCard
                downloadScriptCard
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .task(id: session.sessionId) {
            _ = try? await terminal.sessionProxyGetStatus(sessionId: session.sessionId)
        }
    }

    private var sessionProxyCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(
                    isOn: Binding(
                        get: { proxyStatus.enabled },
                        set: { next in
                            guard next != proxyStatus.enabled, !isTogglingProxy else { return }
                            Task {
                                do {
                                    let st = try await terminal.sessionProxySetEnabled(
                                        sessionId: session.sessionId,
                                        enabled: next,
                                        injectEnv: true
                                    )
                                    toast.show(st.enabled ? "已开启会话代理" : "已关闭会话代理")
                                } catch {
                                    toast.show(error.localizedDescription, isError: true)
                                }
                            }
                        }
                    )
                ) {
                    Text("会话代理")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(AgPalette.textPrimary)
                }
                .tint(AgPalette.indigo)
                .disabled(isTogglingProxy)

                HStack(spacing: 7) {
                    Circle()
                        .fill(proxyStatus.enabled ? AgPalette.green : AgPalette.textMuted)
                        .frame(width: 7, height: 7)
                    Text(proxyStatusSummary)
                        .font(AgFont.mono(12.5))
                        .foregroundColor(proxyStatus.enabled ? AgPalette.cyan : AgPalette.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isTogglingProxy {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                            .scaleEffect(0.75)
                    }
                }
            }
        }
    }

    private var systemUpdateCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("系统更新")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                HStack(spacing: 10) {
                    AgPrimaryButton(
                        title: "更新系统",
                        isLoading: activeSystemMode == "upgrade"
                    ) {
                        triggerSystemUpdate(mode: "upgrade", dismissOnStart: true)
                    }
                    .disabled(isSystemUpdating)

                    AgSecondaryButton(
                        title: "刷新软件源",
                        tint: AgPalette.cyan,
                        isLoading: activeSystemMode == "refresh"
                    ) {
                        triggerSystemUpdate(mode: "refresh", dismissOnStart: false)
                    }
                    .disabled(isSystemUpdating)
                }
            }
        }
    }

    private var downloadScriptCard: some View {
        AgCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("拉取脚本 / 文件")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(AgPalette.textPrimary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("URL")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    TextField("https://raw.githubusercontent.com/...", text: $downloadURL)
                        .font(AgFont.mono(13.5))
                        .foregroundColor(AgPalette.textPrimary)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 42)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AgPalette.borderStrong, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("保存路径")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    TextField("留空保存至当前目录 / 临时脚本", text: $destPath)
                        .font(AgFont.mono(13.5))
                        .foregroundColor(AgPalette.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 42)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AgPalette.borderStrong, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("执行参数（可选）")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(AgPalette.textSecondary)
                    TextField("执行参数（可选）", text: $scriptArgs)
                        .font(AgFont.mono(13.5))
                        .foregroundColor(AgPalette.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .frame(minHeight: 42)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AgPalette.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(AgPalette.borderStrong, lineWidth: 1))
                }

                if let prog = downloadProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        if prog.totalBytes > 0 && prog.percent > 0 {
                            ProgressView(value: Double(min(100, max(0, prog.percent))), total: 100)
                                .tint(AgPalette.cyan)
                        } else {
                            ProgressView()
                                .progressViewStyle(LinearProgressViewStyle(tint: AgPalette.cyan))
                        }
                        HStack {
                            Text(prog.message.isEmpty ? "正在拉取..." : prog.message)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(AgPalette.cyan)
                                .lineLimit(1)
                            Spacer()
                            if prog.percent > 0 {
                                Text("\(prog.percent)%")
                                    .font(AgFont.mono(11.5))
                                    .foregroundColor(AgPalette.cyan)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                HStack(spacing: 10) {
                    AgSecondaryButton(
                        title: "拉取到服务器",
                        tint: AgPalette.cyan,
                        isLoading: activeDownloadExecute == false
                    ) {
                        triggerDownload(executeInTerminal: false)
                    }
                    .disabled(isDownloading)

                    AgPrimaryButton(
                        title: "拉取并执行",
                        isLoading: activeDownloadExecute == true
                    ) {
                        triggerDownload(executeInTerminal: true)
                    }
                    .disabled(isDownloading)
                }
            }
        }
    }

    private func triggerSystemUpdate(mode: String, dismissOnStart: Bool) {
        guard !isSystemUpdating else { return }
        activeSystemMode = mode
        let sid = session.sessionId
        let term = terminal
        let toastCenter = toast
        if dismissOnStart {
            onDismissSheet()
        }
        Task {
            defer { activeSystemMode = nil }
            do {
                _ = try await term.sessionProxySystemUpdate(sessionId: sid, mode: mode)
                if !dismissOnStart {
                    toastCenter.show("已发送刷新命令")
                }
            } catch {
                toastCenter.show(error.localizedDescription, isError: true)
            }
        }
    }

    private func triggerDownload(executeInTerminal: Bool) {
        let cleanURL = downloadURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else {
            toast.show("请输入 URL", isError: true)
            return
        }
        guard !isDownloading else { return }
        let req = ProxyDownloadRequest(
            sessionId: session.sessionId,
            url: cleanURL,
            destPath: destPath.trimmingCharacters(in: .whitespacesAndNewlines),
            executeInTerminal: executeInTerminal,
            scriptArgs: scriptArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        activeDownloadExecute = executeInTerminal
        let term = terminal
        let toastCenter = toast
        if executeInTerminal {
            onDismissSheet()
        }
        Task {
            defer { activeDownloadExecute = nil }
            do {
                let res = try await term.sessionProxyDownload(req)
                if !executeInTerminal {
                    toastCenter.show(res.savedPath.isEmpty ? "已拉取到服务器" : "已保存 \(res.savedPath)")
                }
            } catch {
                toastCenter.show(error.localizedDescription, isError: true)
            }
        }
    }
}
