import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SftpSheetView: View {
    @EnvironmentObject private var app: AppCoordinator
    @EnvironmentObject private var sftp: SftpStore
    @EnvironmentObject private var terminal: TerminalStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var toast: ToastCenter
    let session: SessionInfo
    var initialPath: String = ""

    @Environment(\.dismiss) private var dismiss

    @State private var currentPath: String = "/"
    @State private var parentPath: String = "/"
    @State private var allEntries: [SFTPFileEntry] = []
    @State private var showHidden = false
    @State private var isLoading = true
    @State private var isBusyAction = false
    @State private var errorMessage: String?

    @State private var showUploadPicker = false
    @State private var exportURL: URL?
    @State private var showMkdirSheet = false
    @State private var renamingEntry: SFTPFileEntry?
    @State private var chmodEntry: SFTPFileEntry?
    @State private var compressEntry: SFTPFileEntry?
    @State private var deletingEntry: SFTPFileEntry?
    @State private var peerTransferEntry: SFTPFileEntry?
    @State private var editingFile: RemoteFileContent?

    private var visibleEntries: [SFTPFileEntry] {
        let base = showHidden ? allEntries : allEntries.filter { !$0.name.hasPrefix(".") }
        return base.sorted { a, b in
            if a.isDir != b.isDir { return a.isDir && !b.isDir }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private var activeSessionTransfers: [TransferProgress] {
        sftp.activeTransfers.values
            .filter { $0.sessionId == session.sessionId }
            .sorted { $0.transferId < $1.transferId }
    }

    private var canGoUp: Bool {
        currentPath != "/" && !parentPath.isEmpty && parentPath != currentPath
    }

    private var breadcrumbSegments: [(label: String, path: String)] {
        let trimmed = currentPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return [("/", "/")] }
        var result: [(String, String)] = [("/", "/")]
        var running = ""
        for part in trimmed.split(separator: "/").map(String.init) {
            running += "/\(part)"
            result.append((part, running))
        }
        return result
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                breadcrumbAndToolbar

                ForEach(activeSessionTransfers) { transfer in
                    transferBanner(transfer)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    AgBanner(text: errorMessage, color: AgPalette.red)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }

                Divider().overlay(AgPalette.border)
                contentBody
            }
            .background(AgPalette.bg.ignoresSafeArea())
            .navigationTitle("文件 · \(session.serverName.isEmpty ? session.host : session.serverName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(AgPalette.textSecondary)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showMkdirSheet = true } label: {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(AgPalette.indigoLight)
                    }
                    .disabled(isBusyAction)

                    Button { showUploadPicker = true } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(AgPalette.cyan)
                    }
                    .disabled(isBusyAction)
                }
            }
            .task {
                let start = initialPath.isEmpty ? (session.homeDir.isEmpty ? "/" : session.homeDir) : initialPath
                await loadDirectory(start)
            }
            .onChange(of: terminal.liveFollowedCwdVersion) { _ in
                guard settingsStore.settings.sftpFollowTerminal else { return }
                let nextDir = terminal.currentRemoteDir(for: session.sessionId)
                if !nextDir.isEmpty, nextDir != currentPath {
                    Task { await loadDirectory(nextDir) }
                }
            }
            .onChange(of: sftp.peerDoneVersion) { _ in
                let targetSid = sftp.lastPeerDoneSessionId
                if targetSid.isEmpty || targetSid == session.sessionId {
                    Task { await loadDirectory(currentPath) }
                }
            }
            .sheet(isPresented: $showUploadPicker) {
                SftpUploadDocumentPicker { urls in
                    if !urls.isEmpty { uploadFiles(urls) }
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { exportURL != nil },
                    set: { if !$0 { cleanupExportURL() } }
                )
            ) {
                if let url = exportURL {
                    SftpActivityShareSheet(items: [url]) { cleanupExportURL() }
                }
            }
            .sheet(isPresented: $showMkdirSheet) {
                SftpNameInputSheet(title: "新建目录", label: "目录名称", initialValue: "", confirmTitle: "创建") { folderName in
                    try await sftp.sftpMkdir(sessionId: session.sessionId, path: joinRemotePath(currentPath, folderName))
                    await loadDirectory(currentPath)
                }
            }
            .sheet(item: $renamingEntry) { entry in
                SftpNameInputSheet(title: "重命名", label: "新名称", initialValue: entry.name, confirmTitle: "确定") { newName in
                    let newPath = joinRemotePath(remoteParentDir(entry.path), newName)
                    try await sftp.sftpRename(sessionId: session.sessionId, oldPath: entry.path, newPath: newPath)
                    await loadDirectory(currentPath)
                }
            }
            .sheet(item: $chmodEntry) { entry in
                SftpChmodSheet(
                    entry: entry,
                    onApplyOctal: { octal in
                        try await sftp.sftpChmod(sessionId: session.sessionId, path: entry.path, modeOctal: octal)
                        await loadDirectory(currentPath)
                    },
                    onAlignSibling: {
                        let msg = try await sftp.sftpAlignPermissions(sessionId: session.sessionId, path: entry.path)
                        if !msg.isEmpty { toast.show(msg) }
                        await loadDirectory(currentPath)
                    }
                )
            }
            .sheet(item: $compressEntry) { entry in
                SftpCompressSheet(entry: entry) { format in
                    let outPath = try await sftp.sftpCompress(
                        sessionId: session.sessionId,
                        remoteDir: currentPath,
                        names: [entry.name],
                        format: format
                    )
                    toast.show(outPath.isEmpty ? "已打包压缩" : "已生成 \((outPath as NSString).lastPathComponent)")
                    await loadDirectory(currentPath)
                }
            }
            .sheet(item: $peerTransferEntry) { entry in
                SftpPeerTransferSheet(srcSession: session, entry: entry)
                    .injectStores(app)
            }
            .sheet(item: $editingFile) { file in
                SftpEditorSheet(file: file) { updatedContent in
                    try await sftp.sftpWriteText(sessionId: session.sessionId, path: file.path, content: updatedContent)
                    toast.show("已保存")
                    await loadDirectory(currentPath)
                }
            }
            .alert(
                "确认删除",
                isPresented: Binding(get: { deletingEntry != nil }, set: { if !$0 { deletingEntry = nil } }),
                presenting: deletingEntry
            ) { target in
                Button("取消", role: .cancel) { deletingEntry = nil }
                Button("删除", role: .destructive) {
                    deletingEntry = nil
                    performDelete(target)
                }
            } message: { target in
                Text(target.isDir ? "将递归删除目录「\(target.name)」及全部内容，确定继续？" : "确定删除「\(target.name)」？")
            }
        }
        .onDisappear {
            cleanupExportURL()
        }
    }

    private var breadcrumbAndToolbar: some View {
        HStack(spacing: 6) {
            Button {
                if canGoUp { Task { await loadDirectory(parentPath) } }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(canGoUp ? AgPalette.textPrimary : AgPalette.textMuted.opacity(0.4))
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(AgPalette.cardElevated))
            }
            .buttonStyle(.plain)
            .disabled(!canGoUp)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(breadcrumbSegments.enumerated()), id: \.offset) { idx, seg in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(AgPalette.textMuted)
                        }
                        let isLast = idx == breadcrumbSegments.count - 1
                        Button { Task { await loadDirectory(seg.path) } } label: {
                            Text(seg.label)
                                .font(AgFont.mono(12.5, weight: isLast ? .semibold : .regular))
                                .foregroundColor(isLast ? AgPalette.cyan : AgPalette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: 6).fill(isLast ? AgPalette.cyan.opacity(0.12) : Color.clear))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 4)

            topIconButton("house", tint: AgPalette.textSecondary) {
                let home = session.homeDir.isEmpty ? "/" : session.homeDir
                Task { await loadDirectory(home) }
            }
            topIconButton(showHidden ? "eye" : "eye.slash", tint: showHidden ? AgPalette.cyan : AgPalette.textMuted) {
                showHidden.toggle()
            }
            topIconButton("arrow.clockwise", tint: AgPalette.textSecondary) {
                Task { await loadDirectory(currentPath) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AgPalette.surface)
    }

    private func topIconButton(_ name: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 13.5))
                .foregroundColor(tint)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
    }

    private func transferBanner(_ t: TransferProgress) -> some View {
        let st = t.status.lowercased()
        let isCanceled = st == "cancelled" || st == "canceled"
        let isErr = st == "error" || st == "failed"
        let isDone = st == "completed" || st == "done"
        let isActive = !SftpStore.isFinished(st)
        let accent: Color = isErr ? AgPalette.red : (isCanceled ? AgPalette.amber : (isDone ? AgPalette.green : AgPalette.cyan))
        let iconName: String = isErr ? "exclamationmark.triangle.fill" : (isCanceled ? "slash.circle.fill" : (isDone ? "checkmark.circle.fill" : "arrow.up.arrow.down.circle.fill"))
        let dirLabel = t.direction == "upload" ? "上传" : (t.direction == "peer" ? "跨机传输" : "下载")

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(accent)

                Text("\(dirLabel) \(t.fileName)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(accent)
                    .lineLimit(1)

                Spacer()

                if isErr || isCanceled {
                    Text(isCanceled ? "已取消" : (t.error.isEmpty ? "失败" : t.error))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(accent)
                        .lineLimit(1)
                } else {
                    Text("\(min(100, max(0, t.percent)))%")
                        .font(AgFont.mono(11.5, weight: .semibold))
                        .foregroundColor(isDone ? AgPalette.green : AgPalette.textSecondary)
                }

                if isActive {
                    Button("取消") {
                        Task { await sftp.cancelTransfer(sessionId: session.sessionId, transferId: t.transferId) }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(AgPalette.amber)
                }
            }
            ProgressView(value: Double(min(100, max(0, t.percent))), total: 100)
                .tint(isErr ? AgPalette.red : (isCanceled ? AgPalette.amber : (isDone ? AgPalette.green : AgPalette.indigo)))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(AgPalette.card)
    }

    @ViewBuilder
    private var contentBody: some View {
        if isLoading && allEntries.isEmpty {
            VStack {
                Spacer()
                ProgressView().progressViewStyle(CircularProgressViewStyle(tint: AgPalette.cyan))
                Spacer()
            }
        } else if visibleEntries.isEmpty {
            AgEmptyState(icon: "folder", title: "空目录", subtitle: nil)
        } else {
            List {
                ForEach(visibleEntries) { entry in
                    SftpEntryRowView(
                        entry: entry,
                        onPrimaryTap: { handleEntryTap(entry) },
                        onEdit: { openTextEditor(entry) },
                        onDownload: { exportEntry(entry) },
                        onPeerTransfer: { peerTransferEntry = entry },
                        onRename: { renamingEntry = entry },
                        onChmod: { chmodEntry = entry },
                        onCompress: { compressEntry = entry },
                        onExtract: { extractArchive(entry) },
                        onDelete: { deletingEntry = entry }
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable { await loadDirectory(currentPath) }
        }
    }

    private func loadDirectory(_ path: String) async {
        isLoading = true
        errorMessage = nil
        do {
            let res = try await sftp.sftpList(sessionId: session.sessionId, path: path)
            currentPath = res.path.isEmpty ? "/" : res.path
            parentPath = res.parent.isEmpty ? "/" : res.parent
            allEntries = res.entries
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func handleEntryTap(_ entry: SFTPFileEntry) {
        if entry.isDir {
            Task { await loadDirectory(entry.path) }
        } else if entry.size <= 1_048_576 && !SftpArchiveHelper.isArchive(entry.name) {
            openTextEditor(entry)
        } else {
            exportEntry(entry)
        }
    }

    private func openTextEditor(_ entry: SFTPFileEntry) {
        guard !entry.isDir else { return }
        if entry.size > 1_048_576 {
            toast.show("文件超过 1 MB，请下载查看", isError: true)
            return
        }
        runAsyncAction {
            editingFile = try await sftp.sftpReadText(sessionId: session.sessionId, path: entry.path)
        }
    }

    private func uploadFiles(_ urls: [URL]) {
        runAsyncAction {
            let count = try await sftp.sftpUploadURLs(sessionId: session.sessionId, urls: urls, remoteDir: currentPath)
            toast.show("已上传 \(count) 个文件")
            await loadDirectory(currentPath)
        }
    }

    private func exportEntry(_ entry: SFTPFileEntry) {
        runAsyncAction {
            exportURL = try await sftp.sftpDownloadToTemp(sessionId: session.sessionId, entry: entry)
        }
    }

    private func extractArchive(_ entry: SFTPFileEntry) {
        runAsyncAction {
            let msg = try await sftp.sftpExtract(sessionId: session.sessionId, path: entry.path)
            toast.show(msg.isEmpty ? "已解压" : msg)
            await loadDirectory(currentPath)
        }
    }

    private func performDelete(_ entry: SFTPFileEntry) {
        runAsyncAction {
            try await sftp.sftpDelete(sessionId: session.sessionId, path: entry.path)
            await loadDirectory(currentPath)
        }
    }

    private func runAsyncAction(_ work: @escaping () async throws -> Void) {
        isBusyAction = true
        Task {
            defer { isBusyAction = false }
            do {
                try await work()
            } catch {
                toast.show(error.localizedDescription, isError: true)
            }
        }
    }

    private func cleanupExportURL() {
        if let url = exportURL {
            let parent = url.deletingLastPathComponent()
            if parent.lastPathComponent.hasPrefix("export-") {
                try? FileManager.default.removeItem(at: parent)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        exportURL = nil
    }

    private func joinRemotePath(_ dir: String, _ name: String) -> String {
        if dir.isEmpty || dir == "/" { return "/\(name)" }
        return dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
    }

    private func remoteParentDir(_ fullPath: String) -> String {
        let trimmed = fullPath.hasSuffix("/") && fullPath.count > 1 ? String(fullPath.dropLast()) : fullPath
        guard let slash = trimmed.lastIndex(of: "/"), slash != trimmed.startIndex else { return "/" }
        return String(trimmed[..<slash])
    }
}
