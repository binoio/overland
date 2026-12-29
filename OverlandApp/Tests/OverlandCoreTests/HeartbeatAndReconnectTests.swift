import XCTest
@testable import OverlandCore

final class HeartbeatTargetTests: XCTestCase {
    func testParseUsesFallbackWhenBlank() {
        XCTAssertEqual(
            HeartbeatTarget.parse("", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "gw.corp.com", port: 443)
        )
        XCTAssertEqual(
            HeartbeatTarget.parse("   ", fallbackHost: "gw.corp.com:8443"),
            HeartbeatTarget(host: "gw.corp.com", port: 8443)
        )
        XCTAssertNil(HeartbeatTarget.parse("", fallbackHost: ""))
    }

    func testParseHostPortAndURLForms() {
        XCTAssertEqual(
            HeartbeatTarget.parse("intranet.corp.com", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "intranet.corp.com", port: 443)
        )
        XCTAssertEqual(
            HeartbeatTarget.parse("10.0.0.1:53", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "10.0.0.1", port: 53)
        )
        XCTAssertEqual(
            HeartbeatTarget.parse("https://internal.corp.com:8443/health", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "internal.corp.com", port: 8443)
        )
        XCTAssertEqual(
            HeartbeatTarget.parse("http://internal.corp.com/ping", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "internal.corp.com", port: 80)
        )
        XCTAssertEqual(
            HeartbeatTarget.parse("[fd00::1]:443", fallbackHost: "gw.corp.com"),
            HeartbeatTarget(host: "fd00::1", port: 443)
        )
        XCTAssertNil(HeartbeatTarget.parse("badhost:0", fallbackHost: "gw.corp.com"))
        XCTAssertNil(HeartbeatTarget.parse("badhost:99999", fallbackHost: "gw.corp.com"))
    }
}

final class HeartbeatMonitorTests: XCTestCase {
    func testTriggersConnectionLostAfterConsecutiveFailures() async {
        let recorder = HeartbeatEventRecorder()
        let monitor = HeartbeatMonitor(
            probe: { _, _, _ in false },
            interfaceExists: { _ in true },
            failureThreshold: 3,
            probeTimeout: 1,
            minInterval: 0.02
        )

        let target = HeartbeatTarget(host: "10.0.0.1", port: 443)
        await monitor.start(target: target, interfaceName: "utun9", interval: 0.02) { event in
            recorder.append(event)
        }

        let lost = await waitUntil {
            recorder.events.contains {
                if case .connectionLost = $0 { return true }
                return false
            }
        }
        XCTAssertTrue(lost, "events: \(recorder.events)")
        let running = await monitor.isRunning
        XCTAssertFalse(running, "monitor stops itself after declaring connection lost")
        XCTAssertEqual(
            recorder.events.filter {
                if case .probeFailed = $0 { return true }
                return false
            }.count,
            3
        )
    }

    func testResetsFailureCounterAfterSuccessfulProbe() async {
        let sequence = ProbeSequence([false, false, true, false, false, true])
        let recorder = HeartbeatEventRecorder()
        let monitor = HeartbeatMonitor(
            probe: { _, _, _ in sequence.next() },
            interfaceExists: { _ in true },
            failureThreshold: 3,
            probeTimeout: 1,
            minInterval: 0.015
        )

        await monitor.start(target: HeartbeatTarget(host: "10.0.0.1", port: 443), interfaceName: nil, interval: 0.015) { event in
            recorder.append(event)
        }

        let sawTwoSuccesses = await waitUntil {
            recorder.events.filter {
                if case .probeSucceeded = $0 { return true }
                return false
            }.count >= 2
        }
        await monitor.stop()
        XCTAssertTrue(sawTwoSuccesses, "events: \(recorder.events)")
        XCTAssertFalse(recorder.events.contains {
            if case .connectionLost = $0 { return true }
            return false
        })
    }

    func testDetectsMissingTunnelInterfaceImmediately() async {
        let recorder = HeartbeatEventRecorder()
        let monitor = HeartbeatMonitor(
            probe: { _, _, _ in true },
            interfaceExists: { _ in false },
            failureThreshold: 3,
            probeTimeout: 1,
            minInterval: 0.02
        )

        await monitor.start(target: HeartbeatTarget(host: "10.0.0.1", port: 443), interfaceName: "utun7", interval: 0.02) { event in
            recorder.append(event)
        }

        let lost = await waitUntil {
            recorder.events.contains(.interfaceMissing("utun7"))
                && recorder.events.contains {
                    if case .connectionLost = $0 { return true }
                    return false
                }
        }
        XCTAssertTrue(lost, "events: \(recorder.events)")
    }

    func testPauseAndResumeSuspendsProbing() async {
        let recorder = HeartbeatEventRecorder()
        let monitor = HeartbeatMonitor(
            probe: { _, _, _ in true },
            interfaceExists: { _ in true },
            failureThreshold: 3,
            probeTimeout: 1,
            minInterval: 0.02
        )

        await monitor.start(target: HeartbeatTarget(host: "10.0.0.1", port: 443), interfaceName: nil, interval: 0.02) { event in
            recorder.append(event)
        }
        let first = await waitUntil { !recorder.events.isEmpty }
        XCTAssertTrue(first)

        await monitor.pause()
        let countAtPause = recorder.events.count
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(recorder.events.count, countAtPause, "no probes should run while paused")

        await monitor.resume(after: 0.01)
        let resumed = await waitUntil { recorder.events.count > countAtPause }
        await monitor.stop()
        XCTAssertTrue(resumed)
    }
}

final class ReconnectPolicyTests: XCTestCase {
    func testBackoffDelaysAndMaxAttempts() {
        let policy = ReconnectPolicy(maxAttempts: 4, backoffDelays: [5, 15, 30])
        XCTAssertNil(policy.delay(forAttempt: 0))
        XCTAssertEqual(policy.delay(forAttempt: 1), 5)
        XCTAssertEqual(policy.delay(forAttempt: 2), 15)
        XCTAssertEqual(policy.delay(forAttempt: 3), 30)
        XCTAssertEqual(policy.delay(forAttempt: 4), 30, "clamps to last delay")
        XCTAssertNil(policy.delay(forAttempt: 5))
    }

    func testShouldStopRetryingOnAuthAndPrivilegeFailures() {
        let authFailure = ConnectionFailure.classify("Sign-in failed: user cancelled SAML login")
        XCTAssertTrue(ReconnectPolicy.shouldStopRetrying(for: authFailure))

        let adminCancelled = ConnectionFailure.classify("Administrator authorization was cancelled or denied.")
        XCTAssertTrue(ReconnectPolicy.shouldStopRetrying(for: adminCancelled))

        let gatewayRejected = ConnectionFailure.classify("Invalid credentials")
        XCTAssertTrue(ReconnectPolicy.shouldStopRetrying(for: gatewayRejected))

        let dropped = ConnectionFailure.classify("The VPN tunnel dropped (gpclient exit code 1)")
        XCTAssertFalse(ReconnectPolicy.shouldStopRetrying(for: dropped))

        let unreachable = ConnectionFailure.classify("dns error: failed to lookup address")
        XCTAssertFalse(ReconnectPolicy.shouldStopRetrying(for: unreachable))
    }
}

// MARK: - Helpers

private final class HeartbeatEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [HeartbeatEvent] = []
    var events: [HeartbeatEvent] { lock.withLock { _events } }
    func append(_ event: HeartbeatEvent) { lock.withLock { _events.append(event) } }
}

private final class ProbeSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool]
    init(_ values: [Bool]) { self.values = values }
    func next() -> Bool {
        lock.withLock {
            guard !values.isEmpty else { return true }
            return values.removeFirst()
        }
    }
}

private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 15_000_000)
    }
    return condition()
}
