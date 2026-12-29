import Foundation
#if canImport(Network)
import Network
#endif

/// Controls retry limits, exponential backoff, and non-retryable failure
/// classification for automatic VPN reconnection.
public struct ReconnectPolicy: Equatable, Sendable {
    public var maxAttempts: Int
    public var backoffDelays: [TimeInterval]

    public static let `default` = ReconnectPolicy(maxAttempts: 3, backoffDelays: [5, 15, 30])

    public init(maxAttempts: Int = 3, backoffDelays: [TimeInterval] = [5, 15, 30]) {
        self.maxAttempts = max(0, maxAttempts)
        self.backoffDelays = backoffDelays.isEmpty ? [5] : backoffDelays
    }

    /// Delay before the given 1-indexed reconnect attempt, or `nil` when the
    /// retry budget is exhausted.
    public func delay(forAttempt attempt: Int) -> TimeInterval? {
        guard attempt >= 1, attempt <= maxAttempts else { return nil }
        let index = min(attempt - 1, backoffDelays.count - 1)
        return max(0, backoffDelays[index])
    }

    /// Failures where retrying automatically would be pointless or intrusive
    /// (authentication failed/cancelled, administrator authorization declined,
    /// gateway rejected credentials, helper misconfigured, or another client
    /// already holds the tunnel).
    public static func shouldStopRetrying(for failure: ConnectionFailure) -> Bool {
        switch failure.kind {
        case .signInIncomplete,
             .authorizationDeclined,
             .gatewayRejected,
             .helperRefused,
             .anotherClientRunning:
            return true
        case .portalUnreachable,
             .tunnelDropped,
             .other:
            return false
        }
    }
}

/// Reports whether the host currently has an active network path and suspends
/// until connectivity returns.
public protocol NetworkReachabilityMonitoring: Sendable {
    var isReachable: Bool { get async }
    /// Suspends until the network is reachable (returning `true`) or the
    /// enclosing `Task` is cancelled (returning `false`).
    func waitUntilReachable() async -> Bool
}

/// `NWPathMonitor`-backed reachability monitor on macOS, with a simple
/// always-reachable fallback on Linux so `OverlandCore` stays cross-platform.
public final class SystemNetworkReachability: NetworkReachabilityMonitoring, @unchecked Sendable {
    #if canImport(Network)
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.bino.overland.reachability")
    private let lock = NSLock()
    private var reachable = true
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.handleUpdate(isSatisfied: path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
        let pending: [CheckedContinuation<Bool, Never>] = lock.withLock {
            let values = Array(waiters.values)
            waiters.removeAll()
            return values
        }
        for cont in pending {
            cont.resume(returning: false)
        }
    }

    public var isReachable: Bool {
        get async {
            lock.withLock { reachable }
        }
    }

    public func waitUntilReachable() async -> Bool {
        if lock.withLock({ reachable }) {
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let resumeImmediately: Bool = lock.withLock {
                    if reachable {
                        return true
                    }
                    waiters[id] = continuation
                    return false
                }
                if resumeImmediately {
                    continuation.resume(returning: true)
                }
            }
        } onCancel: {
            let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
                waiters.removeValue(forKey: id)
            }
            cont?.resume(returning: false)
        }
    }

    private func handleUpdate(isSatisfied: Bool) {
        let toResume: [CheckedContinuation<Bool, Never>] = lock.withLock {
            reachable = isSatisfied
            guard isSatisfied, !waiters.isEmpty else { return [] }
            let values = Array(waiters.values)
            waiters.removeAll()
            return values
        }
        for cont in toResume {
            cont.resume(returning: true)
        }
    }
    #else
    public init() {}

    public var isReachable: Bool {
        get async { true }
    }

    public func waitUntilReachable() async -> Bool {
        !Task.isCancelled
    }
    #endif
}
