import Foundation

public enum AuthMethod: String, Codable, CaseIterable, Sendable {
    case credentials = "Username & Password"
    case browserSSO = "Single Sign-On (Browser / SAML)"
    case clientCertificate = "Client Certificate"
}

/// Which browser `gpclient` should launch for SAML/SSO authentication.
/// Mirrors the `--browser` values accepted by the CLI.
public enum BrowserMode: String, Codable, CaseIterable, Sendable {
    case auto = "auto"
    case systemDefault = "default"
    case chrome = "chrome"
    case firefox = "firefox"

    public var title: String {
        switch self {
        case .auto: return "Automatic (Chrome, Firefox, then default)"
        case .systemDefault: return "System default browser"
        case .chrome: return "Google Chrome"
        case .firefox: return "Firefox"
        }
    }
}

/// How the app obtains root for the tunnel phase. OpenConnect must create the
/// `utun` device as root, so `gpclient connect` runs under one of these.
public enum PrivilegeMode: String, Codable, CaseIterable, Sendable {
    /// The Overland privileged helper: a launchd daemon registered with
    /// SMAppService, approved once in System Settings, driven over XPC.
    case helper
    /// The standard macOS administrator authorization dialog on every
    /// connect (`osascript … with administrator privileges`). Fallback for
    /// unsigned builds or when the helper is not approved.
    case adminPrompt

    public var title: String {
        switch self {
        case .helper: return "Privileged helper (approve once, no prompts)"
        case .adminPrompt: return "Administrator authorization dialog on every connect"
        }
    }

    /// Modes that existed in earlier builds decode to the dialog.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PrivilegeMode(rawValue: raw) ?? .adminPrompt
    }
}

public struct ConnectionProfile: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var portal: String
    public var selectedGatewayServer: String?
    public var username: String
    public var authMethod: AuthMethod
    public var browserMode: BrowserMode
    public var certificatePath: String?
    public var sslKeyPath: String?
    public var disableIPv6: Bool
    public var noDTLS: Bool
    public var ignoreTLSErrors: Bool
    public var fixOpenSSL: Bool
    public var mtu: Int
    public var forceDPD: Int
    public var reconnectTimeout: Int
    public var enableHIP: Bool
    public var rotateHIPValues: Bool
    public var hipRotationIndex: Int
    public var customHIPScriptPath: String?
    public var asGateway: Bool
    public var vpncScriptPath: String?
    public var privilegeMode: PrivilegeMode
    public var autoConnect: Bool
    public var autoReconnect: Bool
    public var heartbeatEnabled: Bool
    public var heartbeatInterval: Int
    public var heartbeatTarget: String
    /// Gateways learned from the portal config on a previous login, so the
    /// user can pick one before the next connection.
    public var knownGateways: [Gateway]

    public init(
        id: UUID = UUID(),
        name: String = "Default Profile",
        portal: String = "",
        selectedGatewayServer: String? = nil,
        username: String = "",
        authMethod: AuthMethod = .browserSSO,
        browserMode: BrowserMode = .systemDefault,
        certificatePath: String? = nil,
        sslKeyPath: String? = nil,
        disableIPv6: Bool = false,
        noDTLS: Bool = false,
        ignoreTLSErrors: Bool = false,
        fixOpenSSL: Bool = false,
        mtu: Int = 0,
        forceDPD: Int = 0,
        reconnectTimeout: Int = 300,
        enableHIP: Bool = true,
        rotateHIPValues: Bool = false,
        hipRotationIndex: Int = 0,
        customHIPScriptPath: String? = nil,
        asGateway: Bool = false,
        vpncScriptPath: String? = nil,
        privilegeMode: PrivilegeMode = .helper,
        autoConnect: Bool = false,
        autoReconnect: Bool = false,
        heartbeatEnabled: Bool = false,
        heartbeatInterval: Int = 60,
        heartbeatTarget: String = "",
        knownGateways: [Gateway] = []
    ) {
        self.id = id
        self.name = name
        self.portal = portal
        self.selectedGatewayServer = selectedGatewayServer
        self.username = username
        self.authMethod = authMethod
        self.browserMode = browserMode
        self.certificatePath = certificatePath
        self.sslKeyPath = sslKeyPath
        self.disableIPv6 = disableIPv6
        self.noDTLS = noDTLS
        self.ignoreTLSErrors = ignoreTLSErrors
        self.fixOpenSSL = fixOpenSSL
        self.mtu = mtu
        self.forceDPD = forceDPD
        self.reconnectTimeout = reconnectTimeout
        self.enableHIP = enableHIP
        self.rotateHIPValues = rotateHIPValues
        self.hipRotationIndex = hipRotationIndex
        self.customHIPScriptPath = customHIPScriptPath
        self.asGateway = asGateway
        self.vpncScriptPath = vpncScriptPath
        self.privilegeMode = privilegeMode
        self.autoConnect = autoConnect
        self.autoReconnect = autoReconnect
        self.heartbeatEnabled = heartbeatEnabled
        self.heartbeatInterval = heartbeatInterval
        self.heartbeatTarget = heartbeatTarget
        self.knownGateways = knownGateways
    }

    // Profiles saved by older builds lack the newer keys; decode them with
    // defaults instead of discarding the whole profile.
    private enum CodingKeys: String, CodingKey {
        case id, name, portal, selectedGatewayServer, username, authMethod, browserMode
        case certificatePath, sslKeyPath, disableIPv6, noDTLS, ignoreTLSErrors, fixOpenSSL
        case mtu, forceDPD, reconnectTimeout, enableHIP, rotateHIPValues, hipRotationIndex, customHIPScriptPath, asGateway
        case vpncScriptPath, privilegeMode, autoConnect, autoReconnect, heartbeatEnabled, heartbeatInterval, heartbeatTarget, knownGateways
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ConnectionProfile()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? defaults.name
        portal = try c.decodeIfPresent(String.self, forKey: .portal) ?? ""
        selectedGatewayServer = try c.decodeIfPresent(String.self, forKey: .selectedGatewayServer)
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? defaults.authMethod
        browserMode = try c.decodeIfPresent(BrowserMode.self, forKey: .browserMode) ?? defaults.browserMode
        certificatePath = try c.decodeIfPresent(String.self, forKey: .certificatePath)
        sslKeyPath = try c.decodeIfPresent(String.self, forKey: .sslKeyPath)
        disableIPv6 = try c.decodeIfPresent(Bool.self, forKey: .disableIPv6) ?? false
        noDTLS = try c.decodeIfPresent(Bool.self, forKey: .noDTLS) ?? false
        ignoreTLSErrors = try c.decodeIfPresent(Bool.self, forKey: .ignoreTLSErrors) ?? false
        fixOpenSSL = try c.decodeIfPresent(Bool.self, forKey: .fixOpenSSL) ?? false
        mtu = try c.decodeIfPresent(Int.self, forKey: .mtu) ?? 0
        forceDPD = try c.decodeIfPresent(Int.self, forKey: .forceDPD) ?? 0
        reconnectTimeout = try c.decodeIfPresent(Int.self, forKey: .reconnectTimeout) ?? defaults.reconnectTimeout
        enableHIP = try c.decodeIfPresent(Bool.self, forKey: .enableHIP) ?? true
        rotateHIPValues = try c.decodeIfPresent(Bool.self, forKey: .rotateHIPValues) ?? false
        hipRotationIndex = try c.decodeIfPresent(Int.self, forKey: .hipRotationIndex) ?? 0
        customHIPScriptPath = try c.decodeIfPresent(String.self, forKey: .customHIPScriptPath)
        asGateway = try c.decodeIfPresent(Bool.self, forKey: .asGateway) ?? false
        vpncScriptPath = try c.decodeIfPresent(String.self, forKey: .vpncScriptPath)
        privilegeMode = try c.decodeIfPresent(PrivilegeMode.self, forKey: .privilegeMode) ?? defaults.privilegeMode
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? false
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? false
        heartbeatEnabled = try c.decodeIfPresent(Bool.self, forKey: .heartbeatEnabled) ?? false
        heartbeatInterval = try c.decodeIfPresent(Int.self, forKey: .heartbeatInterval) ?? defaults.heartbeatInterval
        heartbeatTarget = try c.decodeIfPresent(String.self, forKey: .heartbeatTarget) ?? ""
        knownGateways = try c.decodeIfPresent([Gateway].self, forKey: .knownGateways) ?? []
    }

    public static var `default`: ConnectionProfile {
        ConnectionProfile(name: "Work VPN", portal: "", username: "")
    }
}
