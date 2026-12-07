import Foundation
import Network
import UIKit

final class BackgroundSessionGuard: @unchecked Sendable {
    static let shared = BackgroundSessionGuard()

    private let lock = NSLock()
    private var backgroundTaskId: UIBackgroundTaskIdentifier = .invalid
    private let pathQueue = DispatchQueue(label: "com.yellowdking.gravityssh.netpath", qos: .utility)
    private var pathMonitor: NWPathMonitor?
    private var lastNetworkSignature: String = ""
    private var isInBackground: Bool = false

    var onNetworkHandoff: (@Sendable () -> Void)?

    private init() {}

    func startMonitoringNetwork() {
        lock.lock()
        if pathMonitor != nil {
            lock.unlock()
            return
        }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let sig = Self.signature(for: path)
            self.lock.lock()
            let prev = self.lastNetworkSignature
            self.lastNetworkSignature = sig
            let backgrounded = self.isInBackground
            self.lock.unlock()

            guard !prev.isEmpty, prev != sig, path.status == .satisfied else {
                return
            }
            if !backgrounded {
                GravityCoreBridge.shared.setSuspended(false)
            }
            self.onNetworkHandoff?()
        }
        monitor.start(queue: pathQueue)
    }

    func stopMonitoringNetwork() {
        lock.lock()
        let monitor = pathMonitor
        pathMonitor = nil
        lock.unlock()
        monitor?.cancel()
    }

    @MainActor
    func handleDidEnterBackground(hasActiveWork: Bool) {
        lock.lock()
        isInBackground = true
        lock.unlock()

        updateIdleTimer(activeTerminalVisible: false)

        guard hasActiveWork else {
            endBackgroundTaskIfNeeded()
            GravityCoreBridge.shared.setSuspended(true)
            return
        }

        lock.lock()
        let alreadyRunning = backgroundTaskId != .invalid
        lock.unlock()
        if alreadyRunning { return }

        let newTaskId = UIApplication.shared.beginBackgroundTask(withName: "GravitySSH-SessionGuard") { [weak self] in
            GravityCoreBridge.shared.setSuspended(true)
            self?.endStoredTask()
        }

        if newTaskId == .invalid {
            GravityCoreBridge.shared.setSuspended(true)
            return
        }

        lock.lock()
        backgroundTaskId = newTaskId
        lock.unlock()
    }

    @MainActor
    func handleWillEnterForeground(activeTerminalVisible: Bool) {
        lock.lock()
        isInBackground = false
        lock.unlock()

        endBackgroundTaskIfNeeded()
        GravityCoreBridge.shared.setSuspended(false)
        updateIdleTimer(activeTerminalVisible: activeTerminalVisible)
    }

    @MainActor
    func updateIdleTimer(activeTerminalVisible: Bool) {
        if UIApplication.shared.isIdleTimerDisabled != activeTerminalVisible {
            UIApplication.shared.isIdleTimerDisabled = activeTerminalVisible
        }
    }

    @MainActor
    func endBackgroundTaskIfNeeded() {
        lock.lock()
        let taskId = backgroundTaskId
        backgroundTaskId = .invalid
        lock.unlock()

        if taskId != .invalid {
            UIApplication.shared.endBackgroundTask(taskId)
        }
    }

    private func endStoredTask() {
        lock.lock()
        let taskId = backgroundTaskId
        backgroundTaskId = .invalid
        lock.unlock()

        guard taskId != .invalid else { return }
        if Thread.isMainThread {
            UIApplication.shared.endBackgroundTask(taskId)
        } else {
            DispatchQueue.main.async {
                UIApplication.shared.endBackgroundTask(taskId)
            }
        }
    }

    private static func signature(for path: NWPath) -> String {
        guard path.status == .satisfied else { return "unsatisfied" }
        var kinds: [String] = []
        if path.usesInterfaceType(.wifi) { kinds.append("wifi") }
        if path.usesInterfaceType(.cellular) { kinds.append("cellular") }
        if path.usesInterfaceType(.wiredEthernet) { kinds.append("ethernet") }
        if path.usesInterfaceType(.other) { kinds.append("other") }
        return kinds.isEmpty ? "satisfied" : kinds.joined(separator: "+")
    }
}
