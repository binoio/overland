import XCTest
@testable import Overland
@testable import OverlandCore

@MainActor
final class VpnViewModelTests: XCTestCase {
    private func makeViewModel(
        bridge: BridgeServiceProtocol? = nil,
        storage: VpnViewModelStorage = .ephemeral(),
        stats: InterfaceStatsReader = InterfaceStatsReader(readNetstat: { "" }),
        heartbeatMonitor: HeartbeatMonitor = HeartbeatMonitor(),
        reachability: any NetworkReachabilityMonitoring = AlwaysReachable(),
        reconnectPolicy: ReconnectPolicy = .default
    ) -> VpnViewModel {
        VpnViewModel(
            bridge: bridge ?? MockBridgeService(stepDelayNanoseconds: 0),
            storage: storage,
            statsReader: stats,
            mockBridge: MockBridgeService(stepDelayNanoseconds: 0),
            heartbeatMonitor: heartbeatMonitor,
            reachability: reachability,
            reconnectPolicy: reconnectPolicy
        )
    }

    func testInitialState() {
        let vm = makeViewModel()
        XCTAssertFalse(vm.state.isConnected)
        XCTAssertEqual(vm.selectedTab, .connection)
        XCTAssertTrue(vm.gateways.isEmpty)
        XCTAssertFalse(vm.useMockBridge, "real backend is the default")
    }

    func testConnectAndDisconnectThroughMockBridge() async {
        let vm = makeViewModel()
        vm.profile.portal = "vpn.example.com"

        vm.connect()
        let ok1 = await eventually { vm.state.isConnected }
        XCTAssertTrue(ok1, "state: \(vm.state)")
        XCTAssertEqual(vm.gateways.count, MockBridgeService.sampleGateways.count, "gateways learned during login are kept")
        XCTAssertFalse(vm.logs.isEmpty)

        vm.disconnect()
        let ok2 = await eventually { vm.state.isDisconnected }
        XCTAssertTrue(ok2)
        XCTAssertEqual(vm.metrics, SessionMetrics())
    }

    func testToggleCancelsWhileConnecting() async {
        let vm = makeViewModel(bridge: MockBridgeService(stepDelayNanoseconds: 200_000_000))
        vm.profile.portal = "vpn.example.com"
        vm.connect()
        let ok3 = await eventually { vm.state.isConnecting }
        XCTAssertTrue(ok3)
        vm.toggleConnection()
        let ok4 = await eventually(timeout: 5) { vm.state.isDisconnected }
        XCTAssertTrue(ok4, "state: \(vm.state)")
    }

    func testRefreshGatewaysMergesAndKeepsManualEntries() async {
        let vm = makeViewModel()
        vm.profile.portal = "vpn.example.com"
        vm.addManualGateway(name: "Lab", server: "lab.example.com")
        vm.addManualGateway(name: "dup", server: "lab.example.com")
        XCTAssertEqual(vm.gateways.count, 1)

        vm.refreshGateways()
        let ok5 = await eventually { vm.gateways.count == MockBridgeService.sampleGateways.count + 1 }
        XCTAssertTrue(ok5)
        XCTAssertEqual(vm.gateways.last?.server, "lab.example.com")
        XCTAssertEqual(vm.gateways.first?.priority, 1)

        vm.selectGateway("lab.example.com")
        vm.removeGateway(vm.gateways.last!)
        XCTAssertNil(vm.profile.selectedGatewayServer)
        XCTAssertEqual(vm.gateways.count, MockBridgeService.sampleGateways.count)
    }

    func testRefreshGatewaysRequiresPortal() async {
        let vm = makeViewModel(bridge: GpclientBridgeService(
            customGpclientPath: "/nope",
            locator: BinaryLocator(fileExists: { _ in false }, isExecutable: { _ in false }, bundleURL: nil, searchPath: [], workingDirectory: "/")
        ))
        vm.profile.portal = ""
        vm.refreshGateways()
        let ok6 = await eventually { vm.statusMessage != nil }
        XCTAssertTrue(ok6)
        XCTAssertEqual(vm.statusMessage, BridgeError.portalMissing.localizedDescription)
    }

    func testProfileAndPasswordPersistence() async {
        let storage = VpnViewModelStorage.ephemeral()
        let vm = makeViewModel(storage: storage)
        vm.profile.portal = "vpn.persist.com"
        vm.profile.username = "carol"
        vm.password = "hunter2"
        vm.rememberPassword = true
        vm.profile.knownGateways = [Gateway(name: "A", server: "a.example.com")]
        vm.saveProfile()

        let reloaded = makeViewModel(storage: storage)
        XCTAssertEqual(reloaded.profile.portal, "vpn.persist.com")
        XCTAssertEqual(reloaded.profile.username, "carol")
        XCTAssertEqual(reloaded.password, "hunter2")
        XCTAssertEqual(reloaded.gateways.map(\.server), ["a.example.com"])

        reloaded.rememberPassword = false
        reloaded.saveProfile()
        XCTAssertNil(storage.loadPassword("carol"))
    }

    func testMockBridgeSwitchPersists() {
        let storage = VpnViewModelStorage.ephemeral()
        let vm = makeViewModel(storage: storage)
        vm.setUseMockBridge(true)
        XCTAssertTrue(vm.useMockBridge)
        XCTAssertTrue(makeViewModel(storage: storage).useMockBridge)
    }

    func testMetricsComeFromInterfaceCounters() async {
        let counters = Counters()
        counters.text = netstat(bytesIn: 1000, bytesOut: 500)
        let vm = makeViewModel(stats: InterfaceStatsReader(readNetstat: { counters.text }))
        vm.profile.portal = "vpn.example.com"

        vm.connect()
        let ok7 = await eventually { vm.state.isConnected }
        XCTAssertTrue(ok7)
        XCTAssertEqual(vm.metrics.bytesReceived, 0, "baseline is taken at connect time")

        counters.text = netstat(bytesIn: 6000, bytesOut: 2500)
        guard case .connected(let details) = vm.state else { return XCTFail() }
        vm.refreshMetrics(interface: details.interfaceName, connectedAt: details.connectedAt)
        XCTAssertEqual(vm.metrics.bytesReceived, 5000)
        XCTAssertEqual(vm.metrics.bytesSent, 2000)
    }

    func testLogsAsTextAndClear() {
        let vm = makeViewModel()
        vm.logs = [LogEntry(level: .warn, message: "hello")]
        XCTAssertTrue(vm.logsAsText.contains("[WARN] hello"))
        vm.clearLogs()
        XCTAssertTrue(vm.logs.isEmpty)
    }

    func testAutoConnectOnLaunch() async {
        let vm = makeViewModel()
        vm.profile.portal = "vpn.example.com"
        vm.profile.autoConnect = true
        vm.handleLaunch()
        let ok8 = await eventually { vm.state.isConnected }
        XCTAssertTrue(ok8)
    }

    func testPrepareForTerminationDisconnects() async {
        let vm = makeViewModel()
        vm.profile.portal = "vpn.example.com"
        vm.connect()
        let ok = await eventually { vm.state.isConnected }
        XCTAssertTrue(ok)
        XCTAssertTrue(vm.hasActiveSession)

        await vm.prepareForTermination(timeout: 5)
        XCTAssertTrue(vm.state.isDisconnected)
        XCTAssertFalse(vm.hasActiveSession)
        XCTAssertTrue(vm.logs.contains { $0.message.contains("Quitting") })
    }

    func testPrepareForTerminationIsNoopWhenIdle() async {
        let vm = makeViewModel()
        await vm.prepareForTermination(timeout: 1)
        XCTAssertTrue(vm.state.isDisconnected)
        XCTAssertFalse(vm.logs.contains { $0.message.contains("Quitting") })
    }

    func testUninstallHelperDisconnectsFirst() async {
        let vm = makeViewModel()
        vm.profile.portal = "vpn.example.com"
        vm.connect()
        let connected = await eventually { vm.state.isConnected }
        XCTAssertTrue(connected)

        await vm.uninstallHelper()
        XCTAssertTrue(vm.state.isDisconnected, "the helper owns the tunnel, so it is torn down before unregistering")
        XCTAssertTrue(vm.logs.contains { $0.message.contains("Uninstalling the helper: disconnecting") })
        // In this unsigned test process there is nothing registered; the manager reports that, not an error.
        XCTAssertNotEqual(vm.helperManager.status, .enabled)
    }

    func testAuthCallbackNotificationIsForwardedToBridge() async {
        let vm = makeViewModel()
        NotificationCenter.default.post(
            name: .overlandAuthCallbackReceived,
            object: nil,
            userInfo: ["authData": "globalprotectcallback:abc"]
        )
        let ok9 = await eventually { vm.logs.contains { $0.message.contains("Received auth callback data (mock)") } }
        XCTAssertTrue(ok9)
    }

    func testAppDelegateHandleURLPostsAuthCallback() async {
        let appDelegate = AppDelegate()
        var receivedAuthData: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .overlandAuthCallbackReceived,
            object: nil,
            queue: .main
        ) { notif in
            receivedAuthData = notif.userInfo?["authData"] as? String
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let testURL = URL(string: "globalprotectcallback:cas-as=1&un=alice@example.com&token=secret123")!
        appDelegate.handleURL(testURL)

        XCTAssertEqual(receivedAuthData, "globalprotectcallback:cas-as=1&un=alice@example.com&token=secret123")
    }

    func testHipRotationAdvancesIndexOnConnect() async {
        let storage = VpnViewModelStorage.ephemeral()
        let vm = makeViewModel(storage: storage)
        vm.profile.portal = "vpn.example.com"
        vm.profile.enableHIP = true
        vm.profile.rotateHIPValues = true
        vm.profile.hipRotationIndex = 0
        vm.saveProfile()

        vm.connect()
        XCTAssertEqual(vm.profile.hipRotationIndex, 1)

        let reloaded = makeViewModel(storage: storage)
        XCTAssertEqual(reloaded.profile.hipRotationIndex, 1)

        // Reset state so it's not busy, then connect again
        vm.state = .disconnected
        vm.connect()
        XCTAssertEqual(vm.profile.hipRotationIndex, 2)
    }

    func testAutoReconnectTriggersAfterUnexpectedDropAndWaitsForReachability() async {
        let bridge = ControllableBridge()
        let reachability = ControllableReachability(reachable: false)
        let vm = makeViewModel(
            bridge: bridge,
            reachability: reachability,
            reconnectPolicy: ReconnectPolicy(maxAttempts: 2, backoffDelays: [0.02])
        )
        vm.profile.portal = "vpn.example.com"
        vm.profile.autoReconnect = true

        vm.connect()
        let connected = await eventually { vm.state.isConnected }
        XCTAssertTrue(connected)

        // Simulate unexpected tunnel drop while network is offline.
        await bridge.simulateDrop(message: "The VPN tunnel dropped (gpclient exit code 1)")
        let waiting = await eventually { vm.isAutoReconnecting }
        XCTAssertTrue(waiting)
        let attemptsWhileOffline = await bridge.connectCount
        XCTAssertEqual(attemptsWhileOffline, 1, "should wait until network is reachable")

        // Network returns -> reconnect succeeds.
        await reachability.setReachable(true)
        let reconnected = await eventually { vm.state.isConnected && !vm.isAutoReconnecting }
        XCTAssertTrue(reconnected, "state: \(vm.state)")
        let finalAttempts = await bridge.connectCount
        XCTAssertEqual(finalAttempts, 2)
    }

    func testAutoReconnectStopsImmediatelyWhenAuthFails() async {
        let bridge = ControllableBridge()
        let vm = makeViewModel(
            bridge: bridge,
            reconnectPolicy: ReconnectPolicy(maxAttempts: 3, backoffDelays: [0.02, 0.02, 0.02])
        )
        vm.profile.portal = "vpn.example.com"
        vm.profile.autoReconnect = true

        vm.connect()
        let connected = await eventually { vm.state.isConnected }
        XCTAssertTrue(connected)

        // Next connect attempt fails authentication (e.g. browser SSO cancelled/failed).
        await bridge.setNextConnectError(BridgeError.authFailed("Sign-in failed: browser cancelled"))
        await bridge.simulateDrop(message: "The VPN tunnel dropped (gpclient exit code 1)")

        let stopped = await eventually {
            if case .failed = vm.state { return !vm.isAutoReconnecting }
            return false
        }
        XCTAssertTrue(stopped, "state: \(vm.state), isAutoReconnecting: \(vm.isAutoReconnecting)")
        try? await Task.sleep(nanoseconds: 100_000_000)
        let attempts = await bridge.connectCount
        XCTAssertEqual(attempts, 2, "must not keep retrying after auth failure")
    }

    func testManualDisconnectDoesNotTriggerAutoReconnect() async {
        let bridge = ControllableBridge()
        let vm = makeViewModel(
            bridge: bridge,
            reconnectPolicy: ReconnectPolicy(maxAttempts: 3, backoffDelays: [0.02])
        )
        vm.profile.portal = "vpn.example.com"
        vm.profile.autoReconnect = true

        vm.connect()
        let connected = await eventually { vm.state.isConnected }
        XCTAssertTrue(connected)

        vm.disconnect()
        let disconnected = await eventually { vm.state.isDisconnected }
        XCTAssertTrue(disconnected)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(vm.isAutoReconnecting)
        let attempts = await bridge.connectCount
        XCTAssertEqual(attempts, 1)
    }

    func testHeartbeatFailureTearsDownAndTriggersAutoReconnect() async {
        let bridge = ControllableBridge()
        let failFirstThree = ProbeCounter(failUntil: 3)
        let monitor = HeartbeatMonitor(
            probe: { _, _, _ in failFirstThree.probe() },
            interfaceExists: { _ in true },
            failureThreshold: 3,
            probeTimeout: 1,
            minInterval: 0.02
        )
        let vm = makeViewModel(
            bridge: bridge,
            heartbeatMonitor: monitor,
            reconnectPolicy: ReconnectPolicy(maxAttempts: 2, backoffDelays: [0.02])
        )
        vm.profile.portal = "vpn.example.com"
        vm.profile.autoReconnect = true
        vm.profile.heartbeatEnabled = true
        vm.profile.heartbeatInterval = 0

        vm.connect()
        let connected = await eventually { vm.state.isConnected }
        XCTAssertTrue(connected)

        // After 3 failed heartbeats, Overland tears down the dead tunnel and reconnects.
        let reconnected = await eventually(timeout: 5) {
            await bridge.connectCount >= 2 && vm.state.isConnected
        }
        XCTAssertTrue(reconnected, "state: \(vm.state)")
        let disconnectCount = await bridge.disconnectCount
        XCTAssertGreaterThanOrEqual(disconnectCount, 1)
    }

    // MARK: helpers

    private final class Counters: @unchecked Sendable {
        private let lock = NSLock()
        private var _text = ""
        var text: String {
            get { lock.withLock { _text } }
            set { lock.withLock { _text = newValue } }
        }
    }

    private func netstat(bytesIn: Int, bytesOut: Int) -> String {
        """
        Name  Mtu  Network  Address  Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll
        utun6 1400 <Link#9>            10     0 \(bytesIn)     8     0 \(bytesOut)    0
        """
    }
}


/// Poll a condition on the main actor.
@MainActor
private func eventually(timeout: TimeInterval = 3, _ condition: @escaping @MainActor () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return await condition()
}

private struct AlwaysReachable: NetworkReachabilityMonitoring {
    var isReachable: Bool { get async { true } }
    func waitUntilReachable() async -> Bool { true }
}

private actor ControllableReachability: NetworkReachabilityMonitoring {
    private var reachable: Bool
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    init(reachable: Bool) { self.reachable = reachable }

    var isReachable: Bool { reachable }

    func setReachable(_ value: Bool) {
        reachable = value
        if value {
            let pending = waiters
            waiters.removeAll()
            for cont in pending { cont.resume(returning: true) }
        }
    }

    func waitUntilReachable() async -> Bool {
        if reachable { return true }
        return await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }
}

private actor ControllableBridge: BridgeServiceProtocol {
    private let bus = BridgeEventBus()
    private(set) var currentState: VpnState = .disconnected
    private(set) var connectCount = 0
    private(set) var disconnectCount = 0
    private var nextConnectError: Error?

    func setNextConnectError(_ error: Error?) {
        nextConnectError = error
    }

    func events() -> AsyncStream<BridgeEvent> {
        let stream = bus.stream()
        bus.send(.state(currentState))
        return stream
    }

    func connect(profile: ConnectionProfile, password: String?) async throws {
        connectCount += 1
        currentState = .connecting(status: "Connecting…")
        bus.send(.state(currentState))
        if let err = nextConnectError {
            nextConnectError = nil
            currentState = .failed(message: err.localizedDescription)
            bus.send(.state(currentState))
            throw err
        }
        let details = ConnectedDetails(
            portal: profile.portal,
            gatewayName: "Test GW",
            gatewayServer: "gw.example.com",
            interfaceName: "utun9",
            connectedAt: Date()
        )
        currentState = .connected(details)
        bus.send(.state(currentState))
    }

    func disconnect() async throws {
        disconnectCount += 1
        currentState = .disconnected
        bus.send(.state(.disconnected))
    }

    func simulateDrop(message: String) {
        currentState = .failed(message: message)
        bus.send(.state(currentState))
    }

    func discoverGateways(profile: ConnectionProfile, password: String?) async throws -> [Gateway] { [] }
    func deliverAuthCallback(_ data: String) async throws {}
    func adoptOrphanedSession() async -> Bool { false }
}

private final class ProbeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let failUntil: Int
    init(failUntil: Int) { self.failUntil = failUntil }
    func probe() -> Bool {
        lock.withLock {
            count += 1
            return count > failUntil
        }
    }
}
