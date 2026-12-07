import Combine
import Foundation

private struct BroadcastInputPayload: Codable, Sendable {
    let sessionIds: [String]
    let data: String
}

@MainActor
final class BatchStore: ObservableObject {
    @Published var results: [BatchExecResult] = []
    @Published var isExecuting: Bool = false

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter) {
        self.core = core
        self.lock = lock
        self.toast = toast
    }

    func reset() {
        results.removeAll()
        isExecuting = false
    }

    func clearResults() {
        results.removeAll()
    }

    @discardableResult
    func execute(serverIds: [String], group: String = "", command: String, timeoutSec: Int = 30) async -> Bool {
        guard !isExecuting else { return false }
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            toast.show("请输入命令", isError: true)
            return false
        }
        let cleanIds = serverIds.filter { !$0.isEmpty }
        let cleanGroup = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanIds.isEmpty || !cleanGroup.isEmpty else {
            toast.show("请选择主机", isError: true)
            return false
        }

        isExecuting = true
        defer { isExecuting = false }
        let epoch = lock.loadEpoch
        do {
            let req = BatchExecRequest(
                serverIds: cleanIds,
                group: cleanGroup,
                command: trimmedCmd,
                timeoutSec: max(3, min(300, timeoutSec))
            )
            let list: [BatchExecResult] = try await core.call("batchExecServers", req)
            guard !lock.isLocked, lock.loadEpoch == epoch else { return false }
            results = list
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return false
        }
    }

    func broadcastInput(sessionIds: [String], data: String) async -> Int {
        guard !sessionIds.isEmpty, !data.isEmpty, !lock.isLocked else { return 0 }
        return (try? await core.call(
            "broadcastTerminalInput",
            BroadcastInputPayload(sessionIds: sessionIds, data: data)
        )) ?? 0
    }
}
