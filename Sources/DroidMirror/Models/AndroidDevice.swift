import Foundation

/// Represents an Android device discovered via ADB or Bonjour mDNS.
public struct AndroidDevice: Identifiable, Hashable, Sendable, Codable {
    public enum ConnectionKind: String, Codable, Sendable {
        case wifi
        case usb
        case bonjour

        public var label: String {
            switch self {
            case .wifi: return "Wi-Fi"
            case .usb: return "USB"
            case .bonjour: return "Wi-Fi (Listo)"
            }
        }
    }

    public let id: String
    public var serial: String
    public var hardwareSerial: String?
    public var name: String
    public var model: String?
    public var state: String
    public var connectionKind: ConnectionKind
    public var androidVersion: String?
    public var batteryLevel: Int?
    public var lastConnectedAt: Date?

    public init(
        id: String? = nil,
        serial: String,
        hardwareSerial: String? = nil,
        name: String,
        model: String? = nil,
        state: String = "device",
        connectionKind: ConnectionKind,
        androidVersion: String? = nil,
        batteryLevel: Int? = nil,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id ?? serial
        self.serial = serial
        self.hardwareSerial = hardwareSerial
        self.name = name
        self.model = model
        self.state = state
        self.connectionKind = connectionKind
        self.androidVersion = androidVersion
        self.batteryLevel = batteryLevel
        self.lastConnectedAt = lastConnectedAt
    }

    public var isReadyToConnect: Bool {
        state == "device" || connectionKind == .bonjour
    }

    public var isUnauthorized: Bool {
        state == "unauthorized"
    }
}

/// Discovered mDNS service for Android Wireless Debugging (pairing or connection).
public struct DiscoveredBonjourService: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case connect = "_adb-tls-connect._tcp"
        case pairing = "_adb-tls-pairing._tcp"
    }

    public let id: String
    public let name: String
    public let kind: Kind
    public let host: String?
    public let port: Int?

    public var endpointDisplay: String? {
        guard let host, let port else { return nil }
        return "\(host):\(port)"
    }
}

/// User-configurable mirroring and control parameters.
public struct MirrorConfig: Codable, Equatable, Sendable {
    public var maxSize: Int
    public var maxFPS: Int
    public var bitRateMbps: Int
    public var stayAwake: Bool
    public var turnScreenOffOnConnect: Bool
    public var powerOffOnClose: Bool
    public var syncClipboard: Bool
    public var showTouches: Bool

    public init(
        maxSize: Int = 1600,
        maxFPS: Int = 60,
        bitRateMbps: Int = 8,
        stayAwake: Bool = true,
        turnScreenOffOnConnect: Bool = false,
        powerOffOnClose: Bool = false,
        syncClipboard: Bool = true,
        showTouches: Bool = false
    ) {
        self.maxSize = maxSize
        self.maxFPS = maxFPS
        self.bitRateMbps = bitRateMbps
        self.stayAwake = stayAwake
        self.turnScreenOffOnConnect = turnScreenOffOnConnect
        self.powerOffOnClose = powerOffOnClose
        self.syncClipboard = syncClipboard
        self.showTouches = showTouches
    }

    public var bitRateBps: Int {
        max(1, bitRateMbps) * 1_000_000
    }
}

/// Live telemetry for an active mirroring session.
public struct SessionStats: Equatable, Sendable {
    public var videoWidth: Int = 0
    public var videoHeight: Int = 0
    public var currentFPS: Int = 0
    public var totalFrames: UInt64 = 0
    public var deviceDisplayName: String = ""
    public var physicalScreenOff: Bool = false
}

/// Represents an installed Android app package for quick launching.
public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { packageName }
    public let packageName: String
    public let displayName: String

    public init(packageName: String) {
        self.packageName = packageName
        let lastComponent = packageName.split(separator: ".").last.map(String.init) ?? packageName
        self.displayName = lastComponent.capitalized
    }
}
