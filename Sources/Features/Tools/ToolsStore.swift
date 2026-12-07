import Combine
import Foundation

private struct HistoryListPayload: Codable, Sendable { let serverId: String; let limit: Int }
private struct RunShortcutPayload: Codable, Sendable { let sessionId: String; let shortcutId: String; let execute: Bool }

@MainActor
final class ToolsStore: ObservableObject {
    @Published var shortcuts: [CommandShortcut] = []
    @Published var templates: [BuiltinTemplate] = []
    @Published var history: [CommandRecord] = []

    nonisolated let core: GravityCoreBridge
    let lock: LockStore
    let toast: ToastCenter
    private let terminal: TerminalStore

    init(core: GravityCoreBridge = .shared, lock: LockStore, toast: ToastCenter, terminal: TerminalStore) {
        self.core = core
        self.lock = lock
        self.toast = toast
        self.terminal = terminal
    }

    func refresh() async {
        let epoch = lock.loadEpoch
        guard !lock.isLocked else { return }
        async let scTask: [CommandShortcut]? = try? core.callEmpty("listShortcuts")
        async let tplTask: [BuiltinTemplate]? = try? core.callEmpty("listOpsTemplates")
        async let histTask: [CommandRecord]? = try? core.call("listCommandHistory", HistoryListPayload(serverId: "", limit: 200))
        let (scs, tpls, hist) = await (scTask, tplTask, histTask)
        guard !lock.isLocked, lock.loadEpoch == epoch else { return }
        if let scs { shortcuts = scs }
        if let tpls { templates = tpls }
        if let hist { history = hist }
    }

    func reset() {
        shortcuts.removeAll(); templates.removeAll(); history.removeAll()
    }

    func saveShortcut(_ sc: CommandShortcut) async -> Bool {
        do {
            let _: CommandShortcut = try await core.call("saveShortcut", sc)
            let epoch = lock.loadEpoch
            if let list: [CommandShortcut] = try? await core.callEmpty("listShortcuts"),
               !lock.isLocked, lock.loadEpoch == epoch {
                shortcuts = list
            }
            toast.show("已保存快捷命令")
            return true
        } catch {
            toast.show(error.localizedDescription, isError: true); return false
        }
    }

    func deleteShortcut(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteShortcut", ["id": id])
            shortcuts.removeAll { $0.id == id }
            toast.show("已删除快捷命令")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func runShortcut(_ sc: CommandShortcut, sessionId: String, execute: Bool) async {
        let targets = terminal.broadcastTargets(for: sessionId)
        if !execute {
            fillAcrossTargets(targets, text: sc.command)
            return
        }
        do {
            for targetSid in targets {
                let _: Bool = try await core.call("runShortcut", RunShortcutPayload(sessionId: targetSid, shortcutId: sc.id, execute: true))
            }
            let epoch = lock.loadEpoch
            if let list: [CommandShortcut] = try? await core.callEmpty("listShortcuts"),
               !lock.isLocked, lock.loadEpoch == epoch {
                shortcuts = list
            }
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func fillAdHocCommand(_ command: String, sessionId: String) {
        let targets = terminal.broadcastTargets(for: sessionId)
        fillAcrossTargets(targets, text: command)
    }

    func runAdHocCommand(_ command: String, sessionId: String, execute: Bool = true) async {
        let targets = terminal.broadcastTargets(for: sessionId)
        if !execute {
            fillAcrossTargets(targets, text: command)
            return
        }
        var norm = command.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        while norm.last == "\n" { norm.removeLast() }
        guard !norm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        if norm.contains("\n") {
            do {
                let rawId = "raw:\(norm)"
                for targetSid in targets {
                    let _: Bool = try await core.call(
                        "runShortcut",
                        RunShortcutPayload(sessionId: targetSid, shortcutId: rawId, execute: true)
                    )
                }
                return
            } catch {
                toast.show(error.localizedDescription, isError: true)
                return
            }
        }

        // Single-line command: execute on primary session (which already broadcasts via serial FIFO writeQueue when broadcast is active).
        terminal.executeTerminalCommand(sessionId: sessionId, command: norm)
    }

    private func fillAcrossTargets(_ targets: [String], text: String) {
        guard !targets.isEmpty else { return }
        // Note: TerminalSessionController.fillInput dispatches via userInputHandler (broadcastBox) when broadcast is active,
        // so calling fillTerminalInput on the active session once would already broadcast if bracketed paste doesn't prompt;
        // when multiple sessions are targeted and no PasteGuard prompt is triggered, broadcastBox sends to all targets.
        let primary = targets[0]
        if terminal.terminalControllers[primary] != nil {
            terminal.fillTerminalInput(sessionId: primary, text: text)
        } else if let data = text.data(using: .utf8) {
            terminal.sendTerminalBytes(sessionId: primary, data: data)
        }
    }

    func saveTemplate(_ tpl: BuiltinTemplate) async -> Bool {
        do {
            let _: BuiltinTemplate = try await core.call("saveOpsTemplate", tpl)
            templates = (try? await core.callEmpty("listOpsTemplates")) ?? templates
            toast.show("已保存模板")
            return true
        } catch { toast.show(error.localizedDescription, isError: true); return false }
    }

    func deleteTemplate(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteOpsTemplate", ["id": id])
            templates.removeAll { $0.id == id }
            toast.show("已删除模板")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func loadPresets() async {
        do {
            let res: PresetLoadResult = try await core.callEmpty("loadPresetTemplates")
            templates = res.templates.isEmpty ? ((try? await core.callEmpty("listOpsTemplates")) ?? templates) : res.templates
            toast.show(res.added > 0 ? "已加载 \(res.added) 项预设模板" : "预设模板已是最新")
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func refreshHistory(serverId: String = "") async {
        let epoch = lock.loadEpoch
        if let list: [CommandRecord] = try? await core.call("listCommandHistory", HistoryListPayload(serverId: serverId, limit: 200)),
           !lock.isLocked, lock.loadEpoch == epoch {
            history = list
        }
    }

    func deleteHistory(_ id: String) async {
        do {
            let _: Bool = try await core.call("deleteHistoryEntry", ["id": id])
            history.removeAll { $0.id == id }
        } catch { toast.show(error.localizedDescription, isError: true) }
    }

    func clearHistory(serverId: String = "") async {
        do {
            let _: Bool = try await core.call("clearHistory", ["serverId": serverId])
            await refreshHistory(serverId: serverId)
            toast.show("已清空命令历史")
        } catch { toast.show(error.localizedDescription, isError: true) }
    }
}
