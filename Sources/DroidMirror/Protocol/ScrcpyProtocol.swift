import Foundation

/// Wire-protocol constants and binary serializers matching `Genymobile/scrcpy` v5.2.
public enum ScrcpyProtocol {
    public static let serverVersion = "5.2"
    public static let deviceNameFieldLength = 64
    public static let packetHeaderSize = 12
    public static let maxPacketSize = 64 * 1024 * 1024
    public static let injectTextMaxLength = 300
    public static let clipboardTextMaxLength = (1 << 18) - 14

    public static let codecH264: UInt32 = 0x68323634 // "h264"
    public static let codecH265: UInt32 = 0x68323635 // "h265"

    public static let pointerIDMouse: UInt64 = UInt64.max
    public static let pointerIDGenericFinger: UInt64 = UInt64.max - 1

    public enum ControlMessageType: UInt8, Sendable {
        case injectKeycode = 0
        case injectText = 1
        case injectTouchEvent = 2
        case injectScrollEvent = 3
        case backOrScreenOn = 4
        case expandNotificationPanel = 5
        case expandSettingsPanel = 6
        case collapsePanels = 7
        case getClipboard = 8
        case setClipboard = 9
        case setDisplayPower = 10
        case rotateDevice = 11
        case startApp = 16
        case resetVideo = 17
    }

    public enum CopyKey: UInt8, Sendable {
        case none = 0
        case copy = 1
        case cut = 2
    }

    public enum DeviceMessageType: UInt8, Sendable {
        case clipboard = 0
        case ackClipboard = 1
        case uhidOutput = 2
    }
}

/// Video stream header parsed from `scrcpy-server` v5.2 demuxer packets.
public enum ScrcpyStreamPacketHeader: Equatable, Sendable {
    case session(width: Int, height: Int, clientResized: Bool)
    case media(isConfig: Bool, isKeyFrame: Bool, pts: UInt64, payloadSize: Int)

    private static let flagConfig: UInt64 = 1 << 62
    private static let flagKeyFrame: UInt64 = 1 << 61
    private static let ptsMask: UInt64 = flagKeyFrame - 1

    public static func parse(_ data: Data) -> ScrcpyStreamPacketHeader? {
        guard data.count == ScrcpyProtocol.packetHeaderSize else { return nil }
        let bytes = [UInt8](data)

        // MSB == 1 indicates a 12-byte session header (resolution / display change).
        if (bytes[0] & 0x80) != 0 {
            let clientResized = (bytes[3] & 1) != 0
            let width = Int(readUInt32BE(bytes, offset: 4))
            let height = Int(readUInt32BE(bytes, offset: 8))
            return .session(width: width, height: height, clientResized: clientResized)
        }

        let ptsFlags = readUInt64BE(bytes, offset: 0)
        let payloadSize = Int(readUInt32BE(bytes, offset: 8))
        let isConfig = (ptsFlags & flagConfig) != 0
        let isKeyFrame = (ptsFlags & flagKeyFrame) != 0
        let pts = ptsFlags & ptsMask
        return .media(isConfig: isConfig, isKeyFrame: isKeyFrame, pts: pts, payloadSize: payloadSize)
    }
}

/// Client-to-device control messages serialized per `app/src/control_msg.c`.
public enum ScrcpyControlMessage: Sendable {
    case injectKeycode(
        action: AndroidKeyEventAction,
        keycode: AndroidKeyCode,
        repeatCount: UInt32 = 0,
        metaState: AndroidMetaState = .none
    )
    case injectText(String)
    case injectTouch(
        action: AndroidMotionEventAction,
        pointerID: UInt64,
        x: Int32,
        y: Int32,
        screenWidth: UInt16,
        screenHeight: UInt16,
        pressure: Float,
        actionButton: AndroidMotionButtons = .none,
        buttons: AndroidMotionButtons = .none
    )
    case injectScroll(
        x: Int32,
        y: Int32,
        screenWidth: UInt16,
        screenHeight: UInt16,
        hScroll: Float,
        vScroll: Float,
        buttons: AndroidMotionButtons = .none
    )
    case backOrScreenOn(action: AndroidKeyEventAction)
    case expandNotificationPanel
    case expandSettingsPanel
    case collapsePanels
    case getClipboard(copyKey: ScrcpyProtocol.CopyKey = .none)
    case setClipboard(sequence: UInt64, text: String, paste: Bool)
    case setDisplayPower(on: Bool)
    case rotateDevice
    case startApp(String)
    case resetVideo

    public func serialize() -> Data {
        var buf = Data()
        switch self {
        case let .injectKeycode(action, keycode, repeatCount, metaState):
            buf.append(ScrcpyProtocol.ControlMessageType.injectKeycode.rawValue)
            buf.append(action.rawValue)
            buf.appendBigEndian(keycode.rawValue)
            buf.appendBigEndian(repeatCount)
            buf.appendBigEndian(metaState.rawValue)

        case let .injectText(text):
            buf.append(ScrcpyProtocol.ControlMessageType.injectText.rawValue)
            let truncated = utf8TruncatedData(text, maxBytes: ScrcpyProtocol.injectTextMaxLength)
            buf.appendBigEndian(UInt32(truncated.count))
            buf.append(truncated)

        case let .injectTouch(action, pointerID, x, y, screenWidth, screenHeight, pressure, actionButton, buttons):
            buf.append(ScrcpyProtocol.ControlMessageType.injectTouchEvent.rawValue)
            buf.append(action.rawValue)
            buf.appendBigEndian(pointerID)
            buf.appendBigEndian(UInt32(bitPattern: x))
            buf.appendBigEndian(UInt32(bitPattern: y))
            buf.appendBigEndian(screenWidth)
            buf.appendBigEndian(screenHeight)
            buf.appendBigEndian(floatToU16FixedPoint(pressure))
            buf.appendBigEndian(actionButton.rawValue)
            buf.appendBigEndian(buttons.rawValue)

        case let .injectScroll(x, y, screenWidth, screenHeight, hScroll, vScroll, buttons):
            buf.append(ScrcpyProtocol.ControlMessageType.injectScrollEvent.rawValue)
            buf.appendBigEndian(UInt32(bitPattern: x))
            buf.appendBigEndian(UInt32(bitPattern: y))
            buf.appendBigEndian(screenWidth)
            buf.appendBigEndian(screenHeight)
            let hNorm = max(-1.0 as Float, min(1.0 as Float, hScroll / 16.0))
            let vNorm = max(-1.0 as Float, min(1.0 as Float, vScroll / 16.0))
            buf.appendBigEndian(UInt16(bitPattern: floatToI16FixedPoint(hNorm)))
            buf.appendBigEndian(UInt16(bitPattern: floatToI16FixedPoint(vNorm)))
            buf.appendBigEndian(buttons.rawValue)

        case let .backOrScreenOn(action):
            buf.append(ScrcpyProtocol.ControlMessageType.backOrScreenOn.rawValue)
            buf.append(action.rawValue)

        case .expandNotificationPanel:
            buf.append(ScrcpyProtocol.ControlMessageType.expandNotificationPanel.rawValue)

        case .expandSettingsPanel:
            buf.append(ScrcpyProtocol.ControlMessageType.expandSettingsPanel.rawValue)

        case .collapsePanels:
            buf.append(ScrcpyProtocol.ControlMessageType.collapsePanels.rawValue)

        case let .getClipboard(copyKey):
            buf.append(ScrcpyProtocol.ControlMessageType.getClipboard.rawValue)
            buf.append(copyKey.rawValue)

        case let .setClipboard(sequence, text, paste):
            buf.append(ScrcpyProtocol.ControlMessageType.setClipboard.rawValue)
            buf.appendBigEndian(sequence)
            buf.append(paste ? 1 : 0)
            let truncated = utf8TruncatedData(text, maxBytes: ScrcpyProtocol.clipboardTextMaxLength)
            buf.appendBigEndian(UInt32(truncated.count))
            buf.append(truncated)

        case let .setDisplayPower(on):
            buf.append(ScrcpyProtocol.ControlMessageType.setDisplayPower.rawValue)
            buf.append(on ? 1 : 0)

        case .rotateDevice:
            buf.append(ScrcpyProtocol.ControlMessageType.rotateDevice.rawValue)

        case let .startApp(name):
            buf.append(ScrcpyProtocol.ControlMessageType.startApp.rawValue)
            let truncated = utf8TruncatedData(name, maxBytes: 255)
            buf.append(UInt8(truncated.count))
            buf.append(truncated)

        case .resetVideo:
            buf.append(ScrcpyProtocol.ControlMessageType.resetVideo.rawValue)
        }
        return buf
    }
}

/// Device-to-client messages deserialized per `app/src/device_msg.c`.
public enum ScrcpyDeviceMessage: Equatable, Sendable {
    case clipboard(String)
    case ackClipboard(sequence: UInt64)
    case uhidOutput(id: UInt16, data: Data)

    /// Attempts to deserialize one message from `buffer`, removing consumed bytes on success.
    /// Returns `nil` when more bytes are needed. Throws on unknown/invalid message type.
    public static func consume(from buffer: inout Data) throws -> ScrcpyDeviceMessage? {
        guard let firstByte = buffer.first else { return nil }
        guard let type = ScrcpyProtocol.DeviceMessageType(rawValue: firstByte) else {
            throw ScrcpyProtocolError.unknownDeviceMessageType(firstByte)
        }

        switch type {
        case .clipboard:
            guard buffer.count >= 5 else { return nil }
            let len = Int(readUInt32BE([UInt8](buffer.prefix(5)), offset: 1))
            guard len >= 0, len <= ScrcpyProtocol.clipboardTextMaxLength + 16 else {
                throw ScrcpyProtocolError.invalidPayloadLength(len)
            }
            let total = 5 + len
            guard buffer.count >= total else { return nil }
            let payload = Data(buffer.dropFirst(5).prefix(len))
            buffer = Data(buffer.dropFirst(total))
            let text = String(data: payload, encoding: .utf8) ?? ""
            return .clipboard(text)

        case .ackClipboard:
            guard buffer.count >= 9 else { return nil }
            let seq = readUInt64BE([UInt8](buffer.prefix(9)), offset: 1)
            buffer = Data(buffer.dropFirst(9))
            return .ackClipboard(sequence: seq)

        case .uhidOutput:
            guard buffer.count >= 5 else { return nil }
            let head = [UInt8](buffer.prefix(5))
            let id = readUInt16BE(head, offset: 1)
            let size = Int(readUInt16BE(head, offset: 3))
            let total = 5 + size
            guard buffer.count >= total else { return nil }
            let payload = Data(buffer.dropFirst(5).prefix(size))
            buffer = Data(buffer.dropFirst(total))
            return .uhidOutput(id: id, data: payload)
        }
    }
}

public enum ScrcpyProtocolError: Error, LocalizedError {
    case unknownDeviceMessageType(UInt8)
    case invalidPayloadLength(Int)

    public var errorDescription: String? {
        switch self {
        case let .unknownDeviceMessageType(t):
            return "Tipo de mensaje de dispositivo desconocido: \(t)"
        case let .invalidPayloadLength(len):
            return "Longitud de payload inválida: \(len)"
        }
    }
}

// MARK: - Binary Helpers

func readUInt16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
    (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
}

func readUInt32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
    (UInt32(bytes[offset]) << 24)
        | (UInt32(bytes[offset + 1]) << 16)
        | (UInt32(bytes[offset + 2]) << 8)
        | UInt32(bytes[offset + 3])
}

func readUInt64BE(_ bytes: [UInt8], offset: Int) -> UInt64 {
    let msb = UInt64(readUInt32BE(bytes, offset: offset))
    let lsb = UInt64(readUInt32BE(bytes, offset: offset + 4))
    return (msb << 32) | lsb
}

private func floatToU16FixedPoint(_ value: Float) -> UInt16 {
    let clamped = max(0.0 as Float, min(1.0 as Float, value))
    let scaled = UInt32(clamped * 65536.0)
    return scaled > 0xFFFF ? 0xFFFF : UInt16(scaled)
}

private func floatToI16FixedPoint(_ value: Float) -> Int16 {
    let clamped = max(-1.0 as Float, min(1.0 as Float, value))
    let scaled = Int32(clamped * 32768.0)
    if scaled > 0x7FFF { return 0x7FFF }
    if scaled < -0x8000 { return -0x8000 }
    return Int16(scaled)
}

private func utf8TruncatedData(_ string: String, maxBytes: Int) -> Data {
    var result = Data()
    for char in string {
        let charBytes = Data(String(char).utf8)
        if result.count + charBytes.count > maxBytes {
            break
        }
        result.append(charBytes)
    }
    return result
}

private extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { bytes in
            append(contentsOf: bytes)
        }
    }
}
