import Combine
import Foundation

private struct SFTPPathPayload: Codable, Sendable { let sessionId: String; let remotePath: String }
private struct SFTPRenamePayload: Codable, Sendable { let sessionId: String; let oldPath: String; let newPath: String }
private struct SFTPChmodPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let modeOctal: String }
private struct SFTPWriteTextPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let content: String }
private struct SFTPUploadPayload: Codable, Sendable { let sessionId: String; let localPaths: [String]; let remoteDir: String }
private struct SFTPDownloadPayload: Codable, Sendable { let sessionId: String; let remotePath: String; let localDestPath: String }
private struct SFTPCompressPayload: Codable, Sendable { let sessionId: String; let remoteDir: String; let names: [String]; let format: String }

@MainActor
final class SftpStore: ObservableObject {
    @Published var activeTransfers: [String: TransferProgress] = [:]
    @Published var peerDoneVersion: UInt64 = 0
    @Published var lastPeerDoneSessionId: String = ""
    @Published var lastPeerDoneDir: String = ""

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    /// Staging directory inside the app sandbox; set after core bootstrap.
    var tempDir: URL = FileManager.default.temporaryDirectory
    private var transferCleanupTasks: [String: Task<Void, Never>] = [:]

    init(core: GravityCoreBridge = .shared, lock: LockStore) {
        self.core = core
        self.lock = lock
    }

    var hasActiveTransfers: Bool {
        activeTransfers.values.contains { !Self.isFinished($0.status) }
    }

    func handleProgress(_ prog: TransferProgress) {
        guard !lock.isLocked else { return }
        let tid = prog.transferId
        transferCleanupTasks.removeValue(forKey: tid)?.cancel()
        activeTransfers[tid] = prog
        if Self.isFinished(prog.status) {
            let delayNs: UInt64 = Self.isFailure(prog.status) ? 2_400_000_000 : 1_200_000_000
            transferCleanupTasks[tid] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard !Task.isCancelled, let self else { return }
                self.transferCleanupTasks.removeValue(forKey: tid)
                if let cur = self.activeTransfers[tid], Self.isFinished(cur.status) {
                    self.activeTransfers.removeValue(forKey: tid)
                }
            }
        }
    }

    func handlePeerDone(sessionId: String, dstDir: String) {
        guard !lock.isLocked else { return }
        lastPeerDoneSessionId = sessionId
        lastPeerDoneDir = dstDir
        peerDoneVersion &+= 1
    }

    @discardableResult
    func cancelTransfer(sessionId: String, transferId: String = "") async -> Bool {
        struct CancelPayload: Codable, Sendable {
            let transferId: String
            let sessionId: String
        }
        let ok: Bool = (try? await core.call(
            "sftpCancelTransfer",
            CancelPayload(transferId: transferId, sessionId: sessionId)
        )) ?? false
        return ok
    }

    static func isFinished(_ status: String) -> Bool {
        let s = status.lowercased()
        return s == "completed" || s == "done" || s == "cancelled" || s == "canceled" || s == "error" || s == "failed"
    }

    static func isFailure(_ status: String) -> Bool {
        let s = status.lowercased()
        return s == "cancelled" || s == "canceled" || s == "error" || s == "failed"
    }

    func reset() {
        transferCleanupTasks.values.forEach { $0.cancel() }
        transferCleanupTasks.removeAll()
        activeTransfers.removeAll()
        lastPeerDoneSessionId = ""
        lastPeerDoneDir = ""
    }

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
        let stageDir = tempDir.appendingPathComponent("upload-\(UUID().uuidString)", isDirectory: true)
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
        let exportDir = tempDir.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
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

    func transferToServer(
        srcSessionId: String,
        srcPaths: [String],
        dstSessionId: String = "",
        dstServerId: String = "",
        dstDir: String
    ) async throws -> SFTPPeerTransferResult {
        try await core.call(
            "sftpTransferToServer",
            SFTPPeerTransferRequest(
                srcSessionId: srcSessionId,
                srcPaths: srcPaths,
                dstSessionId: dstSessionId,
                dstServerId: dstServerId,
                dstDir: dstDir
            )
        )
    }
}
