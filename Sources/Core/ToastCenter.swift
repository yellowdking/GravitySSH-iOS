import Combine
import Foundation

@MainActor
final class ToastCenter: ObservableObject {
    @Published var toast: ToastMessage? = nil
    private var dismissTask: Task<Void, Never>?

    func show(_ text: String, isError: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        dismissTask?.cancel()
        let msg = ToastMessage(text: trimmed, isError: isError)
        toast = msg
        let msgId = msg.id
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            if !Task.isCancelled, self?.toast?.id == msgId { self?.toast = nil }
        }
    }

    func dismiss(_ id: UUID) {
        if toast?.id == id { toast = nil }
    }
}

@MainActor
final class AppRouter: ObservableObject {
    @Published var selectedTab: AppTab = .servers { didSet { if oldValue != selectedTab { onTabChanged?() } } }
    @Published var isSceneActive: Bool = true
    var onTabChanged: (() -> Void)?
}
