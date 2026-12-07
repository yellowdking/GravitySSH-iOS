import Combine
import Foundation

@MainActor
final class DiagnosticsStore: ObservableObject {
    @Published var summary: DiagnosticSummary = DiagnosticSummary()
    @Published var isLoading: Bool = false

    nonisolated let core: GravityCoreBridge
    let toast: ToastCenter

    private struct LimitPayload: Codable, Sendable { let limit: Int }

    init(core: GravityCoreBridge = .shared, toast: ToastCenter) {
        self.core = core
        self.toast = toast
    }

    func refresh(limit: Int = 50) async {
        isLoading = true
        defer { isLoading = false }
        if let s: DiagnosticSummary = try? await core.call("getDiagnostics", LimitPayload(limit: limit)) {
            summary = s
        }
    }

    func exportText(limit: Int = 200) async -> String? {
        do {
            let text: String = try await core.call("exportDiagnostics", LimitPayload(limit: limit))
            return text
        } catch {
            toast.show(error.localizedDescription, isError: true)
            return nil
        }
    }

    func clear() async {
        do {
            let _: Bool = try await core.callEmpty("clearDiagnostics")
            summary = DiagnosticSummary()
        } catch {
            toast.show(error.localizedDescription, isError: true)
        }
    }

    func reset() { summary = DiagnosticSummary() }
}
