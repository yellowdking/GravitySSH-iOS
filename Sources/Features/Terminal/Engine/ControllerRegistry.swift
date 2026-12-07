import Foundation

final class ControllerRegistry: @unchecked Sendable {
    private static let maxPendingBytes = 64 * 1024
    private static let maxPendingSessions = 32

    private let lock = NSLock()
    private var map: [String: TerminalSessionController] = [:]
    private var pendingChunks: [String: Data] = [:]
    private var pendingOrder: [String] = []
    private var keywordHighlightEnabled: Bool = true

    func feedOrBuffer(sessionId: String, data: Data) {
        guard !sessionId.isEmpty, !data.isEmpty else { return }
        lock.lock()
        if let ctrl = map[sessionId] {
            lock.unlock()
            ctrl.feedRemoteData(data)
            return
        }
        var buf = pendingChunks[sessionId] ?? Data()
        if pendingChunks[sessionId] == nil {
            pendingOrder.append(sessionId)
            while pendingOrder.count > Self.maxPendingSessions {
                pendingChunks.removeValue(forKey: pendingOrder.removeFirst())
            }
        }
        buf.append(data)
        if buf.count > Self.maxPendingBytes {
            buf = Data(buf.suffix(Self.maxPendingBytes))
        }
        pendingChunks[sessionId] = buf
        lock.unlock()
    }

    func set(_ controller: TerminalSessionController, for sessionId: String) {
        while true {
            lock.lock()
            guard let buffered = pendingChunks.removeValue(forKey: sessionId), !buffered.isEmpty else {
                pendingOrder.removeAll { $0 == sessionId }
                map[sessionId] = controller
                lock.unlock()
                return
            }
            pendingOrder.removeAll { $0 == sessionId }
            lock.unlock()
            controller.feedRemoteData(buffered)
        }
    }

    func controller(for sessionId: String) -> TerminalSessionController? {
        lock.lock(); defer { lock.unlock() }; return map[sessionId]
    }

    func remove(for sessionId: String) {
        lock.lock()
        map.removeValue(forKey: sessionId)
        pendingChunks.removeValue(forKey: sessionId)
        pendingOrder.removeAll { $0 == sessionId }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        map.removeAll(); pendingChunks.removeAll(); pendingOrder.removeAll()
        lock.unlock()
    }

    func setKeywordHighlightEnabled(_ enabled: Bool) {
        lock.lock(); keywordHighlightEnabled = enabled; lock.unlock()
    }

    func isKeywordHighlightEnabled() -> Bool {
        lock.lock(); defer { lock.unlock() }; return keywordHighlightEnabled
    }
}
