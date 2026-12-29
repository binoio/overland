import Foundation
#if canImport(Network)
import Network
#endif

/// A parsed TCP target (`host:port`) for periodic keep-alive heartbeat probes.
public struct HeartbeatTarget: Equatable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Parses a user-supplied target (`host`, `host:port`, `[ipv6]:port`, or
    /// `http(s)://host[:port]/...`). If `raw` is blank, falls back to
    /// `fallbackHost` (typically the connected gateway) on port 443.
    public static func parse(_ raw: String, fallbackHost: String) -> HeartbeatTarget? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? fallbackHost.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        guard !effective.isEmpty else { return nil }

        // Full URL form: https://host[:port]/... or http://host[:port]/...
        if effective.contains("://"), let components = URLComponents(string: effective), let host = components.host, !host.isEmpty {
            let defaultPort: Int = components.scheme?.lowercased() == "http" ? 80 : 443
            let rawPort = components.port ?? defaultPort
            guard rawPort > 0, rawPort <= Int(UInt16.max) else { return nil }
            return HeartbeatTarget(host: host, port: UInt16(rawPort))
        }

        // Strip any trailing path component.
        let hostPort: String
        if let slash = effective.firstIndex(of: "/") {
            hostPort = String(effective[..<slash])
        } else {
            hostPort = effective
        }
        guard !hostPort.isEmpty else { return nil }

        // Bracketed IPv6: [::1]:443 or [::1]
        if hostPort.hasPrefix("[") {
            guard let close = hostPort.firstIndex(of: "]") else { return nil }
            let host = String(hostPort[hostPort.index(after: hostPort.startIndex)..<close])
            guard !host.isEmpty else { return nil }
            let rest = hostPort[hostPort.index(after: close)...]
            if rest.isEmpty {
                return HeartbeatTarget(host: host, port: 443)
            }
            guard rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()), port > 0 else { return nil }
            return HeartbeatTarget(host: host, port: port)
        }

        // Unbracketed IPv4 or hostname with optional :port.
        if let colon = hostPort.lastIndex(of: ":"), hostPort.firstIndex(of: ":") == colon {
            let host = String(hostPort[..<colon])
            let portStr = String(hostPort[hostPort.index(after: colon)...])
            guard !host.isEmpty, let port = UInt16(portStr), port > 0 else { return nil }
            return HeartbeatTarget(host: host, port: port)
        }

        return HeartbeatTarget(host: hostPort, port: 443)
    }
}

/// Events emitted by `HeartbeatMonitor`.
public enum HeartbeatEvent: Equatable, Sendable {
    case probeSucceeded(HeartbeatTarget)
    case probeFailed(HeartbeatTarget, consecutiveFailures: Int)
    case interfaceMissing(String)
    case connectionLost(reason: String)
}

/// Runs periodic lightweight TCP keep-alive probes while a VPN tunnel is up,
/// and reports when the tunnel interface disappears or consecutive probes fail.
public actor HeartbeatMonitor {
    public typealias Probe = @Sendable (_ target: HeartbeatTarget, _ interfaceName: String?, _ timeout: TimeInterval) async -> Bool
    public typealias InterfaceChecker = @Sendable (_ interfaceName: String) -> Bool

    private let probe: Probe
    private let interfaceExists: InterfaceChecker
    private let failureThreshold: Int
    private let probeTimeout: TimeInterval
    private let minInterval: TimeInterval

    private var task: Task<Void, Never>?
    private var paused = false
    private var activeTarget: HeartbeatTarget?
    private var activeInterface: String?
    private var activeInterval: TimeInterval = 60
    private var activeHandler: (@Sendable (HeartbeatEvent) -> Void)?
    private var consecutiveFailures = 0

    public init(
        probe: @escaping Probe = HeartbeatMonitor.defaultProbe,
        interfaceExists: @escaping InterfaceChecker = HeartbeatMonitor.defaultInterfaceChecker,
        failureThreshold: Int = 3,
        probeTimeout: TimeInterval = 5,
        minInterval: TimeInterval = 15
    ) {
        self.probe = probe
        self.interfaceExists = interfaceExists
        self.failureThreshold = max(1, failureThreshold)
        self.probeTimeout = max(1, probeTimeout)
        self.minInterval = max(0.01, minInterval)
    }

    public var isRunning: Bool {
        task != nil
    }

    /// Start probing `target` every `interval` seconds (clamped to `minInterval`).
    public func start(
        target: HeartbeatTarget,
        interfaceName: String?,
        interval: TimeInterval,
        onEvent: @escaping @Sendable (HeartbeatEvent) -> Void
    ) {
        stop()
        activeTarget = target
        activeInterface = interfaceName
        activeInterval = max(minInterval, interval)
        activeHandler = onEvent
        consecutiveFailures = 0
        paused = false
        launchLoop(initialDelay: activeInterval)
    }

    /// Pause probing (for example when the system is going to sleep).
    public func pause() {
        paused = true
        task?.cancel()
        task = nil
    }

    /// Resume probing after a pause (e.g. after system wake), waiting `delay`
    /// seconds first so the network stack has time to settle.
    public func resume(after delay: TimeInterval = 3) {
        guard paused, activeTarget != nil, activeHandler != nil else { return }
        paused = false
        consecutiveFailures = 0
        launchLoop(initialDelay: max(0, delay))
    }

    /// Stop probing and clear all state.
    public func stop() {
        task?.cancel()
        task = nil
        paused = false
        activeTarget = nil
        activeInterface = nil
        activeHandler = nil
        consecutiveFailures = 0
    }

    private func launchLoop(initialDelay: TimeInterval) {
        task?.cancel()
        let interval = activeInterval
        task = Task { [weak self] in
            if initialDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(initialDelay * 1_000_000_000))
            }
            while !Task.isCancelled {
                guard let self else { return }
                let shouldContinue = await self.performTick()
                if !shouldContinue || Task.isCancelled {
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    private func performTick() async -> Bool {
        guard !paused, let target = activeTarget, let handler = activeHandler else {
            return false
        }

        if let iface = activeInterface, !iface.isEmpty, !interfaceExists(iface) {
            handler(.interfaceMissing(iface))
            handler(.connectionLost(reason: "Tunnel interface \(iface) is no longer active"))
            stop()
            return false
        }

        let ok = await probe(target, activeInterface, probeTimeout)
        guard !paused, activeTarget != nil else { return false }

        if ok {
            consecutiveFailures = 0
            handler(.probeSucceeded(target))
            return true
        }

        consecutiveFailures += 1
        handler(.probeFailed(target, consecutiveFailures: consecutiveFailures))
        if consecutiveFailures >= failureThreshold {
            let reason = "Heartbeat probe to \(target) failed \(consecutiveFailures) times in a row"
            handler(.connectionLost(reason: reason))
            stop()
            return false
        }
        return true
    }

    // MARK: - Default implementations

    public static let defaultInterfaceChecker: InterfaceChecker = { interfaceName in
        TunInterfaceInspector().snapshot().contains { $0.name == interfaceName }
    }

    public static let defaultProbe: Probe = { target, _, timeout in
        #if canImport(Network)
        guard let port = NWEndpoint.Port(rawValue: target.port) else { return false }
        let host = NWEndpoint.Host(target.host)
        let connection = NWConnection(host: host, port: port, using: .tcp)
        let queue = DispatchQueue(label: "io.bino.overland.heartbeat.\(UUID().uuidString)")

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let gate = ProbeCompletionGate(continuation: continuation, connection: connection)

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        gate.finish(true)
                    case .failed, .cancelled:
                        gate.finish(false)
                    default:
                        break
                    }
                }

                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout) {
                    gate.finish(false)
                }
            }
        } onCancel: {
            connection.cancel()
        }
        #else
        return true
        #endif
    }
}

#if canImport(Network)
private final class ProbeCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private let connection: NWConnection

    init(continuation: CheckedContinuation<Bool, Never>, connection: NWConnection) {
        self.continuation = continuation
        self.connection = connection
    }

    func finish(_ value: Bool) {
        let cont: CheckedContinuation<Bool, Never>? = lock.withLock {
            let c = continuation
            continuation = nil
            return c
        }
        guard let cont else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        cont.resume(returning: value)
    }
}
#endif
