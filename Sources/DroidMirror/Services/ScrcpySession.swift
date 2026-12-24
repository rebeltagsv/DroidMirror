import AppKit
import AVFoundation
import Darwin
import Foundation

public enum ScrcpySessionState: Equatable, Sendable {
    case idle
    case connecting(String)
    case streaming
    case failed(String)

    public var isConnected: Bool {
        if case .streaming = self { return true }
        return false
    }
}

/// Manages a live `scrcpy-server` v5.2 streaming & input control session over ADB (Wi-Fi or USB).
@MainActor
public final class ScrcpySession: ObservableObject {
    @Published public private(set) var state: ScrcpySessionState = .idle
    @Published public private(set) var stats = SessionStats()
    @Published public private(set) var activeSerial: String?
    @Published public var controlWarning: String?
    public var isWindowFocused: Bool = true

    public let decoder = H264DecoderPipeline()

    private let adbManager: ADBManager
    private var serverProcess: Process?
    private var videoSocketFD: Int32 = -1
    private var controlSocketFD: Int32 = -1
    private var forwardedPort: UInt16?
    private var isStopping = false

    private let videoQueue = DispatchQueue(label: "com.droidmirror.video", qos: .userInteractive)
    private let controlReadQueue = DispatchQueue(label: "com.droidmirror.control.read", qos: .utility)
    private let controlWriteQueue = DispatchQueue(label: "com.droidmirror.control.write", qos: .userInteractive)

    private var clipboardTimer: Timer?
    private var lastPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var lastRemoteClipboardText: String = ""
    private var clipboardSequence: UInt64 = 1
    private var syncClipboardEnabled = true

    public init(adbManager: ADBManager) {
        self.adbManager = adbManager
    }

    public func attachDisplayLayer(_ layer: AVSampleBufferDisplayLayer) {
        decoder.attach(displayLayer: layer)
    }

    public func start(device: AndroidDevice, config: MirrorConfig) async {
        await stop()

        isStopping = false
        activeSerial = device.serial
        controlWarning = nil
        syncClipboardEnabled = config.syncClipboard
        stats = SessionStats(deviceDisplayName: device.name, physicalScreenOff: config.turnScreenOffOnConnect)

        do {
            state = .connecting("Preparando servidor en \(device.name)…")
            guard let serverURL = Self.resolveScrcpyServerURL() else {
                throw ScrcpySessionError.serverBinaryMissing
            }

            // If this is a Bonjour-discovered service not yet connected in `adb devices`, connect first.
            var targetSerial = device.serial
            if device.connectionKind == .bonjour {
                state = .connecting("Conectando por Wi-Fi a \(device.name)…")
                _ = try await adbManager.connect(endpoint: device.serial)
                let currentDevices = try await adbManager.listDevices()
                if let matched = currentDevices.first(where: { $0.serial == device.serial || $0.name == device.name }) {
                    targetSerial = matched.serial
                    activeSerial = matched.serial
                }
            }

            guard let adbPath = adbManager.resolveADBPath() else {
                throw ADBError.adbNotFound
            }

            state = .connecting("Enviando motor de transmisión…")
            try await adbManager.pushScrcpyServer(serial: targetSerial, localURL: serverURL)

            let scid = UInt32.random(in: 1...0x7FFF_FFFF)
            let scidHex = String(format: "%08x", scid)
            let socketName = "scrcpy_\(scidHex)"

            guard let localPort = Self.allocateFreeLocalPort() else {
                throw ScrcpySessionError.portAllocationFailed
            }
            forwardedPort = localPort

            try await adbManager.forwardPort(serial: targetSerial, localPort: localPort, remoteSocket: socketName)

            state = .connecting("Iniciando pantalla en tiempo real…")
            let proc = try launchServerProcess(
                adbPath: adbPath,
                serial: targetSerial,
                scidHex: scidHex,
                config: config
            )
            serverProcess = proc

            let (vFD, cFD, deviceName) = try await Task.detached(priority: .userInitiated) {
                try Self.establishSockets(port: localPort)
            }.value

            if isStopping {
                Self.closeSocket(vFD)
                Self.closeSocket(cFD)
                return
            }

            videoSocketFD = vFD
            controlSocketFD = cFD
            stats.deviceDisplayName = deviceName.isEmpty ? device.name : deviceName

            await adbManager.removeForward(serial: targetSerial, localPort: localPort)
            forwardedPort = nil

            state = .streaming
            startVideoReadLoop(socketFD: vFD)
            startControlReadLoop(socketFD: cFD)
            startClipboardSyncIfNeeded()

            if config.turnScreenOffOnConnect {
                send(.setDisplayPower(on: false))
            }
        } catch {
            if !isStopping {
                state = .failed(error.localizedDescription)
            }
            await cleanupResources(serial: activeSerial)
        }
    }

    public func stop() async {
        isStopping = true
        clipboardTimer?.invalidate()
        clipboardTimer = nil

        let serial = activeSerial
        await cleanupResources(serial: serial)
        decoder.reset()
        activeSerial = nil
        stats = SessionStats()
        controlWarning = nil
        state = .idle
    }

    // MARK: - Control Sending

    public func send(_ message: ScrcpyControlMessage) {
        let fd = controlSocketFD
        guard fd >= 0 else { return }
        let payload = message.serialize()
        controlWriteQueue.async {
            _ = Self.sendAll(fd: fd, data: payload)
        }
    }

    public func togglePhysicalScreen() {
        let nextOff = !stats.physicalScreenOff
        stats.physicalScreenOff = nextOff
        send(.setDisplayPower(on: !nextOff))
    }

    public func sendKeyTap(_ keycode: AndroidKeyCode, metaState: AndroidMetaState = .none) {
        send(.injectKeycode(action: .down, keycode: keycode, repeatCount: 0, metaState: metaState))
        send(.injectKeycode(action: .up, keycode: keycode, repeatCount: 0, metaState: metaState))
    }

    public func syncMacClipboardToAndroid(paste: Bool = false) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        lastRemoteClipboardText = text
        clipboardSequence &+= 1
        send(.setClipboard(sequence: clipboardSequence, text: text, paste: paste))
    }

    // MARK: - Private Server & Socket Handling

    private func cleanupResources(serial: String?) async {
        let vFD = videoSocketFD
        let cFD = controlSocketFD
        videoSocketFD = -1
        controlSocketFD = -1
        Self.closeSocket(vFD)
        Self.closeSocket(cFD)

        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
        serverProcess = nil

        if let port = forwardedPort, let serial {
            await adbManager.removeForward(serial: serial, localPort: port)
        }
        forwardedPort = nil
    }

    private func launchServerProcess(
        adbPath: String,
        serial: String,
        scidHex: String,
        config: MirrorConfig
    ) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        var args = [
            "-s", serial, "shell",
            "CLASSPATH=/data/local/tmp/scrcpy-server.jar",
            "app_process", "/", "com.genymobile.scrcpy.Server",
            ScrcpyProtocol.serverVersion,
            "scid=\(scidHex)",
            "log_level=info",
            "tunnel_forward=true",
            "video=true",
            "audio=false",
            "control=true",
            "video_codec=h264",
            "max_size=\(config.maxSize)",
            "max_fps=\(config.maxFPS)",
            "video_bit_rate=\(config.bitRateBps)",
            "cleanup=true",
            "power_on=true"
        ]
        if config.stayAwake {
            args.append("stay_awake=true")
        }
        if config.powerOffOnClose {
            args.append("power_off_on_close=true")
        }
        if config.showTouches {
            args.append("show_touches=true")
        }
        if !config.syncClipboard {
            args.append("clipboard_autosync=false")
        }

        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let logHandler: @Sendable (FileHandle) -> Void = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            if text.contains("INJECT_EVENTS") || text.contains("SecurityException") {
                Task { @MainActor [weak self] in
                    self?.controlWarning = "Tu teléfono bloqueó el control remoto (permiso INJECT_EVENTS). En Xiaomi/Redmi/POCO activa «Depuración USB (Ajustes de seguridad)» en Opciones de desarrollador y reconecta."
                }
            }
        }
        outPipe.fileHandleForReading.readabilityHandler = logHandler
        errPipe.fileHandleForReading.readabilityHandler = logHandler

        process.terminationHandler = { [weak self] _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Task { @MainActor [weak self] in
                guard let self, !self.isStopping else { return }
                if self.state.isConnected {
                    self.state = .failed(errText.isEmpty ? "La conexión con el teléfono se cerró." : errText)
                }
                await self.cleanupResources(serial: self.activeSerial)
            }
        }

        try process.run()
        return process
    }

    private func startVideoReadLoop(socketFD: Int32) {
        videoQueue.async { [weak self] in
            guard let codecData = Self.recvExact(fd: socketFD, length: 4) else {
                self?.handleStreamEnded(reason: "No se recibió la cabecera del códec de video.")
                return
            }
            let codecID = readUInt32BE([UInt8](codecData), offset: 0)
            guard codecID == ScrcpyProtocol.codecH264 else {
                self?.handleStreamEnded(reason: "Códec no soportado: 0x\(String(codecID, radix: 16))")
                return
            }

            var frameCounter: UInt64 = 0
            var fpsWindowCount = 0
            var fpsWindowStart = DispatchTime.now().uptimeNanoseconds

            while true {
                guard let headerData = Self.recvExact(fd: socketFD, length: ScrcpyProtocol.packetHeaderSize),
                      let header = ScrcpyStreamPacketHeader.parse(headerData) else {
                    self?.handleStreamEnded(reason: "Transmisión de video finalizada.")
                    return
                }

                switch header {
                case let .session(width, height, _):
                    Task { @MainActor [weak self] in
                        self?.stats.videoWidth = width
                        self?.stats.videoHeight = height
                    }

                case let .media(isConfig, isKeyFrame, pts, payloadSize):
                    guard payloadSize > 0, payloadSize <= ScrcpyProtocol.maxPacketSize,
                          let payload = Self.recvExact(fd: socketFD, length: payloadSize) else {
                        self?.handleStreamEnded(reason: "Paquete de video interrumpido.")
                        return
                    }

                    self?.decoder.processPacket(
                        data: payload,
                        isConfig: isConfig,
                        isKeyFrame: isKeyFrame,
                        ptsMicroseconds: pts
                    )

                    if !isConfig {
                        frameCounter &+= 1
                        fpsWindowCount += 1
                        let now = DispatchTime.now().uptimeNanoseconds
                        if now - fpsWindowStart >= 1_000_000_000 {
                            let measuredFPS = fpsWindowCount
                            let total = frameCounter
                            fpsWindowCount = 0
                            fpsWindowStart = now
                            Task { @MainActor [weak self] in
                                self?.stats.currentFPS = measuredFPS
                                self?.stats.totalFrames = total
                            }
                        }
                    }
                }
            }
        }
    }

    private func startControlReadLoop(socketFD: Int32) {
        controlReadQueue.async { [weak self] in
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)

            while true {
                let n = Darwin.recv(socketFD, &chunk, chunk.count, 0)
                if n <= 0 {
                    return
                }
                buffer.append(contentsOf: chunk[0..<n])

                do {
                    while let msg = try ScrcpyDeviceMessage.consume(from: &buffer) {
                        if case let .clipboard(text) = msg {
                            Task { @MainActor [weak self] in
                                self?.applyRemoteClipboard(text)
                            }
                        }
                    }
                } catch {
                    return
                }
            }
        }
    }

    private func startClipboardSyncIfNeeded() {
        clipboardTimer?.invalidate()
        guard syncClipboardEnabled else { return }
        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.state.isConnected, self.syncClipboardEnabled, self.isWindowFocused else { return }
                let pb = NSPasteboard.general
                guard pb.changeCount != self.lastPasteboardChangeCount else { return }
                self.lastPasteboardChangeCount = pb.changeCount
                if let text = pb.string(forType: .string), !text.isEmpty, text != self.lastRemoteClipboardText {
                    self.syncMacClipboardToAndroid(paste: false)
                }
            }
        }
    }

    private func applyRemoteClipboard(_ text: String) {
        guard syncClipboardEnabled, !text.isEmpty, text != lastRemoteClipboardText else { return }
        lastRemoteClipboardText = text
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastPasteboardChangeCount = pb.changeCount
    }

    private nonisolated func handleStreamEnded(reason: String) {
        Task { @MainActor [weak self] in
            guard let self, !self.isStopping else { return }
            if self.state.isConnected {
                self.state = .failed(reason)
            }
            await self.cleanupResources(serial: self.activeSerial)
        }
    }

    // MARK: - Low-level Socket Utilities

    private nonisolated static func establishSockets(port: UInt16) throws -> (Int32, Int32, String) {
        var videoFD: Int32 = -1
        for _ in 0..<80 {
            let candidate = connectLocalTCP(port: port)
            if candidate >= 0 {
                var dummy: UInt8 = 0
                let r = Darwin.recv(candidate, &dummy, 1, 0)
                if r == 1 {
                    videoFD = candidate
                    break
                }
                closeSocket(candidate)
            }
            Thread.sleep(forTimeInterval: 0.08)
        }

        guard videoFD >= 0 else {
            throw ScrcpySessionError.connectionTimeout
        }

        let controlFD = connectLocalTCP(port: port)
        guard controlFD >= 0 else {
            closeSocket(videoFD)
            throw ScrcpySessionError.controlSocketFailed
        }

        var one: Int32 = 1
        setsockopt(controlFD, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(controlFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        guard let nameData = recvExact(fd: videoFD, length: ScrcpyProtocol.deviceNameFieldLength) else {
            closeSocket(videoFD)
            closeSocket(controlFD)
            throw ScrcpySessionError.handshakeFailed
        }

        let cleanBytes = nameData.prefix { $0 != 0 }
        let deviceName = String(data: cleanBytes, encoding: .utf8) ?? ""
        return (videoFD, controlFD, deviceName)
    }

    private nonisolated static func connectLocalTCP(port: UInt16) -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if res != 0 {
            Darwin.close(fd)
            return -1
        }
        return fd
    }

    private nonisolated static func recvExact(fd: Int32, length: Int) -> Data? {
        var buf = [UInt8](repeating: 0, count: length)
        var offset = 0
        while offset < length {
            let received = buf.withUnsafeMutableBytes { rawPtr -> Int in
                guard let base = rawPtr.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: offset), length - offset, 0)
            }
            if received <= 0 {
                return nil
            }
            offset += received
        }
        return Data(buf)
    }

    private nonisolated static func sendAll(fd: Int32, data: Data) -> Bool {
        let total = data.count
        var sent = 0
        return data.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return false }
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n <= 0 {
                    return false
                }
                sent += n
            }
            return true
        }
    }

    private nonisolated static func closeSocket(_ fd: Int32) {
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private static func allocateFreeLocalPort() -> UInt16? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else { return nil }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        guard nameRes == 0 else { return nil }
        return UInt16(bigEndian: boundAddr.sin_port)
    }

    public static func resolveScrcpyServerURL() -> URL? {
        if let bundleRes = Bundle.main.resourceURL?.appendingPathComponent("scrcpy-server"),
           FileManager.default.fileExists(atPath: bundleRes.path) {
            return bundleRes
        }
        if let moduleURL = Bundle.module.url(forResource: "scrcpy-server", withExtension: nil) {
            return moduleURL
        }
        let homebrew = URL(fileURLWithPath: "/opt/homebrew/share/scrcpy/scrcpy-server")
        if FileManager.default.fileExists(atPath: homebrew.path) {
            return homebrew
        }
        return nil
    }
}

public enum ScrcpySessionError: Error, LocalizedError {
    case serverBinaryMissing
    case portAllocationFailed
    case connectionTimeout
    case controlSocketFailed
    case handshakeFailed

    public var errorDescription: String? {
        switch self {
        case .serverBinaryMissing:
            return "No se encontró el archivo 'scrcpy-server' en los recursos de la app."
        case .portAllocationFailed:
            return "No se pudo reservar un puerto local para el túnel ADB."
        case .connectionTimeout:
            return "Tiempo de espera agotado conectando al servidor de video en Android. Asegúrate de que la pantalla esté desbloqueada o autorizada."
        case .controlSocketFailed:
            return "No se pudo abrir el canal de control táctil."
        case .handshakeFailed:
            return "Error en el handshake inicial con Android."
        }
    }
}
