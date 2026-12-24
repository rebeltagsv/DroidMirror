import Foundation
import XCTest
@testable import DroidMirror

final class ScrcpyProtocolTests: XCTestCase {
    func testSerializeInjectKeycode() {
        let msg = ScrcpyControlMessage.injectKeycode(
            action: .down,
            keycode: .home,
            repeatCount: 0,
            metaState: .shiftOn
        )
        let bytes = [UInt8](msg.serialize())
        XCTAssertEqual(bytes.count, 14)
        XCTAssertEqual(bytes[0], 0) // SC_CONTROL_MSG_TYPE_INJECT_KEYCODE
        XCTAssertEqual(bytes[1], 0) // ACTION_DOWN
        // keycode = 3 (AKEYCODE_HOME)
        XCTAssertEqual(Array(bytes[2..<6]), [0, 0, 0, 3])
        // repeat = 0
        XCTAssertEqual(Array(bytes[6..<10]), [0, 0, 0, 0])
        // metastate = 1 (AMETA_SHIFT_ON)
        XCTAssertEqual(Array(bytes[10..<14]), [0, 0, 0, 1])
    }

    func testSerializeInjectTouchEvent() {
        let msg = ScrcpyControlMessage.injectTouch(
            action: .down,
            pointerID: ScrcpyProtocol.pointerIDGenericFinger,
            x: 540,
            y: 1200,
            screenWidth: 1080,
            screenHeight: 2400,
            pressure: 1.0,
            actionButton: .primary,
            buttons: .primary
        )
        let bytes = [UInt8](msg.serialize())
        XCTAssertEqual(bytes.count, 32)
        XCTAssertEqual(bytes[0], 2) // SC_CONTROL_MSG_TYPE_INJECT_TOUCH_EVENT
        XCTAssertEqual(bytes[1], 0) // ACTION_DOWN
        // pointer_id = -2 (0xFFFFFFFFFFFFFFFE)
        XCTAssertEqual(Array(bytes[2..<10]), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE])
        // x = 540 (0x0000021C)
        XCTAssertEqual(Array(bytes[10..<14]), [0x00, 0x00, 0x02, 0x1C])
        // y = 1200 (0x000004B0)
        XCTAssertEqual(Array(bytes[14..<18]), [0x00, 0x00, 0x04, 0xB0])
        // width = 1080 (0x0438), height = 2400 (0x0960)
        XCTAssertEqual(Array(bytes[18..<20]), [0x04, 0x38])
        XCTAssertEqual(Array(bytes[20..<22]), [0x09, 0x60])
        // pressure = 1.0 -> 0xFFFF
        XCTAssertEqual(Array(bytes[22..<24]), [0xFF, 0xFF])
        // actionButton = 1, buttons = 1
        XCTAssertEqual(Array(bytes[24..<28]), [0, 0, 0, 1])
        XCTAssertEqual(Array(bytes[28..<32]), [0, 0, 0, 1])
    }

    func testSerializeInjectTextUTF8() {
        let msg = ScrcpyControlMessage.injectText("Hola ñ!")
        let bytes = [UInt8](msg.serialize())
        XCTAssertEqual(bytes[0], 1) // SC_CONTROL_MSG_TYPE_INJECT_TEXT
        let textData = Data("Hola ñ!".utf8)
        XCTAssertEqual(bytes.count, 5 + textData.count)
        XCTAssertEqual(bytes[4], UInt8(textData.count))
    }

    func testSerializeSetClipboardAndDisplayPower() {
        let clip = ScrcpyControlMessage.setClipboard(sequence: 42, text: "abc", paste: true)
        let clipBytes = [UInt8](clip.serialize())
        XCTAssertEqual(clipBytes.count, 17)
        XCTAssertEqual(clipBytes[0], 9)
        XCTAssertEqual(clipBytes[8], 42)
        XCTAssertEqual(clipBytes[9], 1)
        XCTAssertEqual(Array(clipBytes[10..<14]), [0, 0, 0, 3])
        XCTAssertEqual(String(bytes: clipBytes[14..<17], encoding: .utf8), "abc")

        let power = ScrcpyControlMessage.setDisplayPower(on: false)
        XCTAssertEqual([UInt8](power.serialize()), [10, 0])
    }

    func testParseStreamHeaders() {
        // Session header: MSB=1, width=1080, height=2400
        let sessionBytes: [UInt8] = [
            0x80, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x04, 0x38,
            0x00, 0x00, 0x09, 0x60
        ]
        let sessionHeader = ScrcpyStreamPacketHeader.parse(Data(sessionBytes))
        XCTAssertEqual(sessionHeader, .session(width: 1080, height: 2400, clientResized: true))

        // Media config header: flagConfig (bit 62 -> byte0 = 0x40), size = 32
        let configBytes: [UInt8] = [
            0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x20
        ]
        let mediaHeader = ScrcpyStreamPacketHeader.parse(Data(configBytes))
        XCTAssertEqual(mediaHeader, .media(isConfig: true, isKeyFrame: false, pts: 0, payloadSize: 32))
    }

    func testConsumeDeviceMessages() throws {
        var buffer = Data([0, 0, 0, 0, 4]) + Data("test".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0, 7])
        let msg1 = try ScrcpyDeviceMessage.consume(from: &buffer)
        XCTAssertEqual(msg1, .clipboard("test"))
        let msg2 = try ScrcpyDeviceMessage.consume(from: &buffer)
        XCTAssertEqual(msg2, .ackClipboard(sequence: 7))
        XCTAssertTrue(buffer.isEmpty)
    }

    func testConsumeDeviceMessagesAfterNonZeroStartIndex() throws {
        // Simulates real-world socket buffer where ackClipboard (9 bytes) precedes clipboard and uhidOutput.
        var buffer = Data([1, 0, 0, 0, 0, 0, 0, 0, 1])
            + Data([0, 0, 0, 0, 5]) + Data("hello".utf8)
            + Data([2, 0, 3, 0, 2, 0xAA, 0xBB])
        XCTAssertEqual(try ScrcpyDeviceMessage.consume(from: &buffer), .ackClipboard(sequence: 1))
        XCTAssertEqual(try ScrcpyDeviceMessage.consume(from: &buffer), .clipboard("hello"))
        XCTAssertEqual(try ScrcpyDeviceMessage.consume(from: &buffer), .uhidOutput(id: 3, data: Data([0xAA, 0xBB])))
        XCTAssertTrue(buffer.isEmpty)
    }

    func testAnnexBParserExtractsNALsAndAVCC() {
        let sample = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x80, 0x1F, // SPS
            0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80        // PPS (3-byte start code)
        ])
        let nals = H264AnnexBParser.extractNALUnits(from: sample)
        XCTAssertEqual(nals.count, 2)
        XCTAssertEqual(nals[0], Data([0x67, 0x42, 0x80, 0x1F]))
        XCTAssertEqual(nals[1], Data([0x68, 0xCE, 0x3C, 0x80]))

        let avcc = H264AnnexBParser.makeAVCCPayload(from: nals)
        XCTAssertEqual([UInt8](avcc.prefix(5)), [0, 0, 0, 4, 0x67])
    }

    func testADBParsers() {
        let devicesText = """
        List of devices attached
        192.168.1.45:41235     device product:oriole model:Pixel_6 device:oriole transport_id:4
        ABC123456              unauthorized usb:1-1 transport_id:2
        """
        let devices = ADBManager.parseDevicesOutput(devicesText)
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0].serial, "192.168.1.45:41235")
        XCTAssertEqual(devices[0].name, "Pixel 6")
        XCTAssertEqual(devices[0].connectionKind, .wifi)
        XCTAssertEqual(devices[1].connectionKind, .usb)
        XCTAssertTrue(devices[1].isUnauthorized)

        let batteryText = """
        Current Battery Service state:
          AC powered: false
          level: 84
          scale: 100
        """
        XCTAssertEqual(ADBManager.parseBatteryLevel(batteryText), 84)
    }

    func testCoordinateMapper() {
        // Video 1000x2000 inside a 500x1000 container -> exact fit
        let topLeftAppKit = CGPoint(x: 0, y: 1000)
        let mappedTopLeft = VideoCoordinateMapper.mapAppKitPoint(
            topLeftAppKit,
            in: CGSize(width: 500, height: 1000),
            videoWidth: 1000,
            videoHeight: 2000
        )
        XCTAssertEqual(mappedTopLeft, .init(x: 0, y: 0))

        let centerAppKit = CGPoint(x: 250, y: 500)
        let mappedCenter = VideoCoordinateMapper.mapAppKitPoint(
            centerAppKit,
            in: CGSize(width: 500, height: 1000),
            videoWidth: 1000,
            videoHeight: 2000
        )
        XCTAssertEqual(mappedCenter, .init(x: 500, y: 1000))
    }

    @MainActor
    func testMultiDeviceSessionsAreIndependent() {
        let vm = DroidMirrorViewModel()
        let s1 = vm.session(for: "192.168.1.10:5555")
        let s2 = vm.session(for: "192.168.1.20:5555")
        XCTAssertFalse(s1 === s2)
        XCTAssertTrue(s1 === vm.session(for: "192.168.1.10:5555"))

        vm.setFocusedSession(serial: "192.168.1.20:5555")
        XCTAssertTrue(s2.isWindowFocused)
        XCTAssertFalse(s1.isWindowFocused)
    }

    @MainActor
    func testDeviceRenameAndRestore() {
        let vm = DroidMirrorViewModel()
        let serial = "192.168.1.99:41235"
        vm.renameDevice(serial: serial, to: "  Teléfono Trabajo  ")
        XCTAssertEqual(vm.displayName(forSerial: serial, fallback: "23117RA68G"), "Teléfono Trabajo")

        vm.renameDevice(serial: serial, to: "   ")
        XCTAssertEqual(vm.displayName(forSerial: serial, fallback: "23117RA68G"), "23117RA68G")
    }

    @MainActor
    func testPhysicalDeviceDeduplication() {
        let raw: [AndroidDevice] = [
            AndroidDevice(serial: "adb-hw1-abc._adb-tls-connect._tcp", hardwareSerial: "hw1", name: "Redmi", connectionKind: .wifi),
            AndroidDevice(serial: "192.168.1.11:37473", hardwareSerial: "hw1", name: "Redmi", connectionKind: .wifi),
            AndroidDevice(serial: "192.168.1.20:39465", hardwareSerial: "hw2", name: "POCO", connectionKind: .wifi),
            AndroidDevice(serial: "adb-hw2-xyz._adb-tls-connect._tcp", hardwareSerial: "hw2", name: "POCO", connectionKind: .wifi)
        ]

        let result = DroidMirrorViewModel.deduplicatePhysicalDevices(raw)
        XCTAssertEqual(result.visible.count, 2)
        XCTAssertEqual(result.visible.map(\.serial), ["192.168.1.11:37473", "192.168.1.20:39465"])
        XCTAssertEqual(result.duplicatesByKey["hw1"], ["adb-hw1-abc._adb-tls-connect._tcp"])
        XCTAssertEqual(result.duplicatesByKey["hw2"], ["adb-hw2-xyz._adb-tls-connect._tcp"])
    }

    func testParseWLANIPIgnoresLoopbackAndSupportsRoute() {
        let addrOutput = """
        1: lo: <LOOPBACK,UP,LOWER_UP>
            inet 127.0.0.1/8 scope host lo
        36: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP>
            inet 192.168.1.21/24 brd 192.168.1.255 scope global dynamic wlan0
        """
        XCTAssertEqual(ADBManager.parseWLANIP(addrOutput), "192.168.1.21")

        let routeOutput = "192.168.1.0/24 dev wlan0 proto kernel scope link src 192.168.1.44 "
        XCTAssertEqual(ADBManager.parseWLANIP(routeOutput), "192.168.1.44")
    }
}
