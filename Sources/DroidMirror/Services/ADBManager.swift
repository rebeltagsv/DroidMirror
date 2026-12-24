import Foundation

public struct ADBCommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

public enum ADBError: Error, LocalizedError {
    case adbNotFound
    case commandFailed(String)
    case invalidOutput(String)

    public var errorDescription: String? {
        switch self {
        case .adbNotFound:
            return "No se encontró 'adb' en el sistema. Instala Android Platform Tools o empaqueta adb en la app."
        case let .commandFailed(msg):
            return msg.isEmpty ? "El comando ADB falló." : msg
        case let .invalidOutput(msg):
            return "Respuesta inesperada de ADB: \(msg)"
        }
    }
}

/// Manages ADB binary resolution, Wi-Fi pairing/connection, device queries, and file/APK operations.
public final class ADBManager: Sendable {
    public let customADBPath: String?

    public init(customADBPath: String? = nil) {
        self.customADBPath = customADBPath
    }

    public func resolveADBPath() -> String? {
        var candidates: [String] = []
        if let customADBPath, !customADBPath.isEmpty {
            candidates.append(customADBPath)
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("bin/adb").path {
            candidates.append(bundled)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/usr/bin/adb"
        ])

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func run(_ arguments: [String], timeoutSeconds: TimeInterval = 15) async throws -> ADBCommandResult {
        guard let adbPath = resolveADBPath() else {
            throw ADBError.adbNotFound
        }
        return try await Self.executeProcess(executablePath: adbPath, arguments: arguments, timeoutSeconds: timeoutSeconds)
    }

    public func runRawData(_ arguments: [String], timeoutSeconds: TimeInterval = 15) async throws -> Data {
        guard let adbPath = resolveADBPath() else {
            throw ADBError.adbNotFound
        }
        return try await Self.executeProcessData(executablePath: adbPath, arguments: arguments, timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Device Discovery & Wireless Pairing

    public func listDevices() async throws -> [AndroidDevice] {
        let result = try await run(["devices", "-l"])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
        return Self.parseDevicesOutput(result.stdout)
    }

    public func listMDNSServices() async throws -> [DiscoveredBonjourService] {
        let result = try await run(["mdns", "services"])
        if result.exitCode != 0 {
            return []
        }
        return Self.parseMDNSServicesOutput(result.stdout)
    }

    public func pair(host: String, port: Int, code: String) async throws -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await run(["pair", "\(trimmedHost):\(port)", trimmedCode], timeoutSeconds: 20)
        let output = result.combinedOutput
        if result.exitCode != 0 || output.lowercased().contains("failed") || output.lowercased().contains("error") {
            throw ADBError.commandFailed(output)
        }
        return output
    }

    public func connect(endpoint: String) async throws -> String {
        let target = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await run(["connect", target], timeoutSeconds: 15)
        let output = result.combinedOutput
        let lower = output.lowercased()
        if result.exitCode != 0 || lower.contains("failed") || lower.contains("cannot connect") || lower.contains("unable to connect") {
            throw ADBError.commandFailed(output)
        }
        return output
    }

    public func disconnect(serial: String) async throws {
        _ = try await run(["disconnect", serial], timeoutSeconds: 8)
    }

    public func disconnectAll() async throws {
        _ = try await run(["disconnect"], timeoutSeconds: 8)
    }

    /// Enables legacy TCP/IP mode on port 5555 for USB-connected devices (useful for Android 10 or older)
    /// and returns the detected Wi-Fi IP address if available.
    public func enableTCPIPAndGetIP(serial: String, port: Int = 5555) async throws -> String? {
        // Query Wi-Fi IP *before* `adb tcpip` because `adb tcpip` restarts `adbd` over USB briefly.
        let inetResult = try? await run(["-s", serial, "shell", "ip", "-f", "inet", "addr"], timeoutSeconds: 5)
        var detectedIP = Self.parseWLANIP(inetResult?.stdout ?? "")

        if detectedIP == nil {
            let routeResult = try? await run(["-s", serial, "shell", "ip", "route"], timeoutSeconds: 5)
            detectedIP = Self.parseWLANIP(routeResult?.stdout ?? "")
        }

        let tcpip = try await run(["-s", serial, "tcpip", "\(port)"], timeoutSeconds: 10)
        if tcpip.exitCode != 0 {
            throw ADBError.commandFailed(tcpip.combinedOutput)
        }
        return detectedIP
    }

    // MARK: - Device Metadata & Utilities

    public func enrichDevice(_ device: AndroidDevice) async -> AndroidDevice {
        guard device.state == "device" else { return device }
        var updated = device

        async let modelRes = try? run(["-s", device.serial, "shell", "getprop", "ro.product.model"], timeoutSeconds: 5)
        async let hwRes = try? run(["-s", device.serial, "shell", "getprop", "ro.serialno"], timeoutSeconds: 5)
        async let verRes = try? run(["-s", device.serial, "shell", "getprop", "ro.build.version.release"], timeoutSeconds: 5)
        async let batRes = try? run(["-s", device.serial, "shell", "dumpsys", "battery"], timeoutSeconds: 5)

        if let m = await modelRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
            updated.model = m
            updated.name = m
        }
        if let hw = await hwRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines), !hw.isEmpty {
            updated.hardwareSerial = hw
        }
        if let v = await verRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            updated.androidVersion = v
        }
        if let b = await batRes?.stdout {
            updated.batteryLevel = Self.parseBatteryLevel(b)
        }
        return updated
    }

    public func fetchBatteryLevel(serial: String) async -> Int? {
        guard let res = try? await run(["-s", serial, "shell", "dumpsys", "battery"], timeoutSeconds: 5) else {
            return nil
        }
        return Self.parseBatteryLevel(res.stdout)
    }

    public func pushScrcpyServer(serial: String, localURL: URL) async throws {
        let result = try await run([
            "-s", serial,
            "push", localURL.path, "/data/local/tmp/scrcpy-server.jar"
        ], timeoutSeconds: 20)
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
    }

    public func forwardPort(serial: String, localPort: UInt16, remoteSocket: String) async throws {
        let result = try await run([
            "-s", serial,
            "forward", "tcp:\(localPort)", "localabstract:\(remoteSocket)"
        ])
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
    }

    public func removeForward(serial: String, localPort: UInt16) async {
        _ = try? await run(["-s", serial, "forward", "--remove", "tcp:\(localPort)"], timeoutSeconds: 5)
    }

    public func pushFile(serial: String, localURL: URL, remoteDirectory: String = "/sdcard/Download/") async throws -> String {
        let remotePath = remoteDirectory.hasSuffix("/")
            ? "\(remoteDirectory)\(localURL.lastPathComponent)"
            : "\(remoteDirectory)/\(localURL.lastPathComponent)"
        let result = try await run(["-s", serial, "push", localURL.path, remotePath], timeoutSeconds: 120)
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
        return remotePath
    }

    public func installAPK(serial: String, localURL: URL) async throws -> String {
        let result = try await run(["-s", serial, "install", "-r", localURL.path], timeoutSeconds: 120)
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
        return result.combinedOutput
    }

    public func captureScreenshot(serial: String) async throws -> Data {
        let data = try await runRawData(["-s", serial, "exec-out", "screencap", "-p"], timeoutSeconds: 15)
        guard data.count > 8 else {
            throw ADBError.commandFailed("No se pudo capturar la pantalla.")
        }
        return data
    }

    public func listThirdPartyApps(serial: String) async throws -> [InstalledApp] {
        let result = try await run(["-s", serial, "shell", "pm", "list", "packages", "-3"], timeoutSeconds: 10)
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
        return result.stdout
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> InstalledApp? in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("package:") else { return nil }
                let pkg = String(trimmed.dropFirst("package:".count))
                return pkg.isEmpty ? nil : InstalledApp(packageName: pkg)
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func launchApp(serial: String, packageName: String) async throws {
        let result = try await run([
            "-s", serial, "shell", "monkey",
            "-p", packageName,
            "-c", "android.intent.category.LAUNCHER",
            "1"
        ], timeoutSeconds: 10)
        if result.exitCode != 0 {
            throw ADBError.commandFailed(result.combinedOutput)
        }
    }

    // MARK: - Parsers (Testable)

    public static func parseDevicesOutput(_ output: String) -> [AndroidDevice] {
        var devices: [AndroidDevice] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") {
                continue
            }
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 2 else { continue }

            let serial = tokens[0]
            let state = tokens[1]
            var model: String?
            for token in tokens.dropFirst(2) {
                if token.hasPrefix("model:") {
                    model = String(token.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ")
                }
            }

            let isWiFi = serial.contains(":") || serial.contains("_adb-tls-connect")
            let displayName = model ?? serial
            devices.append(
                AndroidDevice(
                    serial: serial,
                    name: displayName,
                    model: model,
                    state: state,
                    connectionKind: isWiFi ? .wifi : .usb
                )
            )
        }
        return devices
    }

    public static func parseMDNSServicesOutput(_ output: String) -> [DiscoveredBonjourService] {
        var services: [DiscoveredBonjourService] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("List of discovered") || line.hasPrefix("*") {
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 3 else { continue }
            let name = parts[0]
            let serviceType = parts[1]
            let endpoint = parts[2]

            let kind: DiscoveredBonjourService.Kind
            if serviceType.contains("_adb-tls-connect") {
                kind = .connect
            } else if serviceType.contains("_adb-tls-pairing") {
                kind = .pairing
            } else {
                continue
            }

            let (host, port) = splitHostPort(endpoint)
            services.append(
                DiscoveredBonjourService(
                    id: "\(name)|\(kind.rawValue)|\(endpoint)",
                    name: name,
                    kind: kind,
                    host: host,
                    port: port
                )
            )
        }
        return services
    }

    public static func parseBatteryLevel(_ output: String) -> Int? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("level:") {
                let valueStr = line.dropFirst("level:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                return Int(valueStr)
            }
        }
        return nil
    }

    public static func parseWLANIP(_ output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("inet ") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                if parts.count >= 2 {
                    let ip = String(parts[1].split(separator: "/").first ?? "")
                    if !ip.isEmpty && !ip.hasPrefix("127.") {
                        return ip
                    }
                }
            } else if let srcRange = line.range(of: " src ") {
                let afterSrc = line[srcRange.upperBound...]
                let ip = String(afterSrc.split(whereSeparator: \.isWhitespace).first ?? "")
                if !ip.isEmpty && !ip.hasPrefix("127.") {
                    return ip
                }
            }
        }
        return nil
    }

    private static func splitHostPort(_ endpoint: String) -> (String?, Int?) {
        guard let lastColon = endpoint.lastIndex(of: ":") else {
            return (endpoint, nil)
        }
        let host = String(endpoint[..<lastColon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let port = Int(endpoint[endpoint.index(after: lastColon)...])
        return (host, port)
    }

    // MARK: - Subprocess Execution

    private static func executeProcess(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async throws -> ADBCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let deadline = DispatchTime.now() + timeoutSeconds
                let waitGroup = DispatchGroup()
                waitGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    process.waitUntilExit()
                    waitGroup.leave()
                }

                if waitGroup.wait(timeout: deadline) == .timedOut {
                    process.terminate()
                    continuation.resume(throwing: ADBError.commandFailed("Tiempo de espera agotado ejecutando adb \(arguments.joined(separator: " "))"))
                    return
                }

                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
                let stderr = String(data: stderrData, encoding: .utf8) ?? ""

                continuation.resume(returning: ADBCommandResult(
                    exitCode: process.terminationStatus,
                    stdout: stdout,
                    stderr: stderr
                ))
            }
        }
    }

    private static func executeProcessData(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                let deadline = DispatchTime.now() + timeoutSeconds
                let waitGroup = DispatchGroup()
                waitGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    process.waitUntilExit()
                    waitGroup.leave()
                }

                if waitGroup.wait(timeout: deadline) == .timedOut {
                    process.terminate()
                    continuation.resume(throwing: ADBError.commandFailed("Tiempo de espera agotado."))
                    return
                }

                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus != 0 {
                    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let err = String(data: stderrData, encoding: .utf8) ?? ""
                    continuation.resume(throwing: ADBError.commandFailed(err))
                    return
                }

                continuation.resume(returning: stdoutData)
            }
        }
    }
}
