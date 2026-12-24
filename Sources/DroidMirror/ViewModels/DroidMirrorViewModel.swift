import AppKit
import Combine
import Foundation

@MainActor
public final class DroidMirrorViewModel: ObservableObject {
    @Published public var devices: [AndroidDevice] = []
    @Published public var savedDevices: [AndroidDevice] = []
    @Published public var customNames: [String: String] = [:]
    @Published public var config: MirrorConfig = MirrorConfig() {
        didSet { persistConfig() }
    }
    @Published public private(set) var sessions: [String: ScrcpySession] = [:]
    @Published public private(set) var sessionDevices: [String: AndroidDevice] = [:]
    @Published public var focusedSerial: String?
    @Published public var installedAppsBySerial: [String: [InstalledApp]] = [:]
    @Published public var isRefreshingDevices = false
    @Published public var isLoadingApps = false
    @Published public var statusBanner: String?
    @Published public var errorBanner: String?
    @Published public var adbPathAvailable: String?

    public let adbManager: ADBManager
    public let bonjourService: BonjourDiscoveryService

    private var cancellables: Set<AnyCancellable> = []
    private var sessionCancellables: [String: AnyCancellable] = [:]
    private var refreshTimer: Timer?
    private var batteryTimers: [String: Timer] = [:]
    private var hardwareSerialCache: [String: String] = [:]
    private var hiddenDuplicatesByKey: [String: [String]] = [:]

    private static let savedDevicesKey = "DroidMirror.SavedDevices.v1"
    private static let configKey = "DroidMirror.MirrorConfig.v1"
    private static let customNamesKey = "DroidMirror.CustomNames.v1"

    public init() {
        let adb = ADBManager()
        self.adbManager = adb
        self.bonjourService = BonjourDiscoveryService()

        loadPersistedData()
        adbPathAvailable = adb.resolveADBPath()

        bonjourService.$connectServices
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.refreshDevices(enrich: false)
                }
            }
            .store(in: &cancellables)
    }

    public var focusedSession: ScrcpySession? {
        if let focusedSerial, let s = sessions[focusedSerial] {
            return s
        }
        return sessions.values.first(where: { $0.state.isConnected })
    }

    public func session(for serial: String) -> ScrcpySession {
        if let existing = sessions[serial] {
            return existing
        }
        let created = ScrcpySession(adbManager: adbManager)
        sessions[serial] = created
        sessionCancellables[serial] = created.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        return created
    }

    public func isDeviceMirroring(_ serial: String) -> Bool {
        if let s = sessions[serial] {
            return s.state.isConnected || {
                if case .connecting = s.state { return true }
                return false
            }()
        }
        return false
    }

    public func startDiscovery() {
        adbPathAvailable = adbManager.resolveADBPath()
        bonjourService.start()
        Task { await refreshDevices(enrich: true) }

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshDevices(enrich: false)
            }
        }
    }

    public func stopDiscovery() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        batteryTimers.values.forEach { $0.invalidate() }
        batteryTimers.removeAll()
        bonjourService.stop()
    }

    public func refreshDevices(enrich: Bool = true) async {
        adbPathAvailable = adbManager.resolveADBPath()
        guard adbPathAvailable != nil else { return }
        isRefreshingDevices = true
        defer { isRefreshingDevices = false }

        do {
            let adbDevices = try await adbManager.listDevices()
            var resolvedDevices: [AndroidDevice] = []
            for var dev in adbDevices {
                if let cachedHW = hardwareSerialCache[dev.serial] {
                    dev.hardwareSerial = cachedHW
                }
                if enrich || (dev.state == "device" && dev.hardwareSerial == nil) {
                    dev = await adbManager.enrichDevice(dev)
                    if let hw = dev.hardwareSerial, !hw.isEmpty {
                        hardwareSerialCache[dev.serial] = hw
                    }
                }
                resolvedDevices.append(dev)
            }

            let adbMDNS = (try? await adbManager.listMDNSServices()) ?? []
            var merged = resolvedDevices
            let existingSerials = Set(resolvedDevices.map(\.serial))

            for service in bonjourService.connectServices + adbMDNS.filter({ $0.kind == .connect }) {
                guard let ep = service.endpointDisplay else { continue }
                if !existingSerials.contains(ep) && !merged.contains(where: { $0.serial == ep }) {
                    merged.append(
                        AndroidDevice(
                            serial: ep,
                            name: "Android Wi-Fi (\(ep))",
                            state: "bonjour",
                            connectionKind: .bonjour
                        )
                    )
                }
            }

            let activeMirrorSerials = Set(sessions.keys.filter { isDeviceMirroring($0) })
            let deduped = Self.deduplicatePhysicalDevices(merged, activeSerials: activeMirrorSerials)
            self.hiddenDuplicatesByKey = deduped.duplicatesByKey
            self.devices = deduped.visible
            updateSavedDevices(from: deduped.visible.filter { $0.state == "device" })
        } catch {
            // Avoid spamming banners during background polling.
        }
    }

    /// Resolves Bonjour endpoint if needed and returns the canonical serial to open in a mirror window.
    public func prepareDeviceForMirror(_ device: AndroidDevice) async -> AndroidDevice? {
        errorBanner = nil
        statusBanner = nil
        var target = device

        if device.connectionKind == .bonjour {
            do {
                _ = try await adbManager.connect(endpoint: device.serial)
                await refreshDevices(enrich: true)
                if let matched = devices.first(where: { $0.serial == device.serial && $0.state == "device" }) {
                    target = matched
                }
            } catch {
                errorBanner = "No se pudo conectar por Wi-Fi a \(device.serial): \(error.localizedDescription)"
                return nil
            }
        }

        sessionDevices[target.serial] = target
        return target
    }

    public func startMirrorSession(for serial: String) async {
        let device = sessionDevices[serial]
            ?? devices.first(where: { $0.serial == serial })
            ?? savedDevices.first(where: { $0.serial == serial })
            ?? AndroidDevice(serial: serial, name: serial, connectionKind: serial.contains(":") ? .wifi : .usb)

        sessionDevices[serial] = device
        let targetSession = session(for: serial)
        if case .connecting = targetSession.state { return }
        if targetSession.state.isConnected { return }

        await targetSession.start(device: device, config: config)

        if targetSession.state.isConnected {
            let enriched = await adbManager.enrichDevice(device)
            sessionDevices[serial] = enriched
            saveDevice(enriched)
            startBatteryPolling(for: serial)
        } else if case let .failed(msg) = targetSession.state {
            errorBanner = "\(device.name): \(msg)"
        }
    }

    public func disconnectSession(serial: String) async {
        batteryTimers[serial]?.invalidate()
        batteryTimers.removeValue(forKey: serial)

        if let s = sessions[serial] {
            await s.stop()
        }
        sessions.removeValue(forKey: serial)
        sessionCancellables.removeValue(forKey: serial)
        sessionDevices.removeValue(forKey: serial)
        if focusedSerial == serial {
            focusedSerial = sessions.keys.first
        }
        await refreshDevices(enrich: false)
    }

    public func disconnectAll() async {
        let serials = Array(sessions.keys)
        for serial in serials {
            batteryTimers[serial]?.invalidate()
            batteryTimers.removeValue(forKey: serial)
            if let s = sessions[serial] {
                await s.stop()
            }
        }
        sessions.removeAll()
        sessionCancellables.removeAll()
        sessionDevices.removeAll()
        focusedSerial = nil
    }

    public func setFocusedSession(serial: String?) {
        focusedSerial = serial
        for (key, sess) in sessions {
            sess.isWindowFocused = (key == serial)
        }
    }

    public func pairWirelessDevice(host: String, port: Int, code: String) async throws -> String {
        let result = try await adbManager.pair(host: host, port: port, code: code)
        statusBanner = "Dispositivo vinculado correctamente por Wi-Fi."
        await refreshDevices(enrich: true)
        return result
    }

    public func connectManualEndpoint(_ endpoint: String) async throws {
        _ = try await adbManager.connect(endpoint: endpoint)
        statusBanner = "Conectado a \(endpoint)."
        await refreshDevices(enrich: true)
    }

    public func convertUSBToWiFi(device: AndroidDevice) async {
        errorBanner = nil
        do {
            guard let ip = try await adbManager.enableTCPIPAndGetIP(serial: device.serial) else {
                errorBanner = "Modo TCP/IP activado, pero no se pudo detectar la IP Wi-Fi del teléfono. Verifica que el Wi-Fi esté conectado."
                return
            }
            let endpoint = "\(ip):5555"
            var connected = false
            var lastError: Error?
            for _ in 0..<4 {
                try await Task.sleep(nanoseconds: 900_000_000)
                do {
                    _ = try await adbManager.connect(endpoint: endpoint)
                    connected = true
                    break
                } catch {
                    lastError = error
                }
            }
            if !connected {
                throw lastError ?? ADBError.commandFailed("No se pudo conectar a \(endpoint)")
            }
            statusBanner = "Wi-Fi activado en \(endpoint). Ya puedes desconectar el cable USB."
            await refreshDevices(enrich: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func handleDroppedOrSelectedFiles(_ urls: [URL], serial: String) async {
        let activeSerial = sessions[serial]?.activeSerial ?? serial
        for url in urls {
            let ext = url.pathExtension.lowercased()
            do {
                if ext == "apk" {
                    statusBanner = "Instalando \(url.lastPathComponent)…"
                    _ = try await adbManager.installAPK(serial: activeSerial, localURL: url)
                    statusBanner = "APK instalado: \(url.lastPathComponent)"
                } else {
                    statusBanner = "Enviando \(url.lastPathComponent) a Descargas…"
                    _ = try await adbManager.pushFile(serial: activeSerial, localURL: url)
                    statusBanner = "Archivo guardado en /sdcard/Download/\(url.lastPathComponent)"
                }
            } catch {
                errorBanner = "Error con \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    public func pickAndSendFiles(serial: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Enviar a Android"
        panel.message = "Selecciona archivos o paquetes .apk para enviar o instalar en tu teléfono."

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            Task {
                await handleDroppedOrSelectedFiles(panel.urls, serial: serial)
            }
        }
    }

    public func takeScreenshotToMac(serial: String) async {
        let activeSerial = sessions[serial]?.activeSerial ?? serial
        do {
            let pngData = try await adbManager.captureScreenshot(serial: activeSerial)
            if let image = NSImage(data: pngData) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            }

            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let filename = "Android_\(formatter.string(from: Date())).png"
            if let fileURL = desktop?.appendingPathComponent(filename) {
                try pngData.write(to: fileURL)
                statusBanner = "Captura guardada en Escritorio y copiada al portapapeles."
            } else {
                statusBanner = "Captura copiada al portapapeles."
            }
        } catch {
            errorBanner = "Error al capturar pantalla: \(error.localizedDescription)"
        }
    }

    public func loadInstalledApps(serial: String) async {
        let activeSerial = sessions[serial]?.activeSerial ?? serial
        isLoadingApps = true
        defer { isLoadingApps = false }
        do {
            installedAppsBySerial[serial] = try await adbManager.listThirdPartyApps(serial: activeSerial)
        } catch {
            errorBanner = "No se pudo listar las apps: \(error.localizedDescription)"
        }
    }

    public func launchApp(_ app: InstalledApp, serial: String) async {
        let activeSerial = sessions[serial]?.activeSerial ?? serial
        do {
            try await adbManager.launchApp(serial: activeSerial, packageName: app.packageName)
        } catch {
            errorBanner = "No se pudo abrir \(app.displayName): \(error.localizedDescription)"
        }
    }

    public func displayName(for device: AndroidDevice) -> String {
        if let hw = device.hardwareSerial, let custom = customNames[hw], !custom.isEmpty {
            return custom
        }
        return displayName(forSerial: device.serial, fallback: device.name)
    }

    public func displayName(forSerial serial: String, fallback: String) -> String {
        if let hw = hardwareSerialCache[serial] ?? sessionDevices[serial]?.hardwareSerial,
           let custom = customNames[hw], !custom.isEmpty {
            return custom
        }
        if let custom = customNames[serial], !custom.isEmpty {
            return custom
        }
        return fallback
    }

    public func renameDevice(serial: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hwKey = hardwareSerialCache[serial]
            ?? devices.first(where: { $0.serial == serial })?.hardwareSerial
            ?? savedDevices.first(where: { $0.serial == serial })?.hardwareSerial
        let key = hwKey ?? serial

        if trimmed.isEmpty {
            customNames.removeValue(forKey: key)
            customNames.removeValue(forKey: serial)
        } else {
            customNames[key] = trimmed
            if key != serial {
                customNames.removeValue(forKey: serial)
            }
        }
        persistCustomNames()
    }

    public func removeSavedDevice(_ device: AndroidDevice) {
        savedDevices.removeAll { $0.id == device.id || $0.serial == device.serial }
        persistSavedDevices()
    }

    public func forgetAndDisconnectDevice(_ device: AndroidDevice) async {
        let groupKey = device.hardwareSerial ?? device.serial
        let serialsToRemove = Set([device.serial] + (hiddenDuplicatesByKey[groupKey] ?? []))

        for s in serialsToRemove {
            if isDeviceMirroring(s) {
                await disconnectSession(serial: s)
            }
            if device.connectionKind == .wifi || device.connectionKind == .bonjour || s.contains(":") || s.contains("_adb-tls-connect") {
                try? await adbManager.disconnect(serial: s)
            }
            hardwareSerialCache.removeValue(forKey: s)
        }

        savedDevices.removeAll { saved in
            serialsToRemove.contains(saved.serial) ||
            (device.hardwareSerial != nil && saved.hardwareSerial == device.hardwareSerial)
        }
        persistSavedDevices()
        await refreshDevices(enrich: false)
    }

    public func forgetAllDevices() async {
        await disconnectAll()
        try? await adbManager.disconnectAll()
        hardwareSerialCache.removeAll()
        hiddenDuplicatesByKey.removeAll()
        savedDevices.removeAll()
        customNames.removeAll()
        persistSavedDevices()
        persistCustomNames()
        statusBanner = "Se desconectaron y eliminaron todos los dispositivos."
        await refreshDevices(enrich: false)
    }

    public static func deduplicatePhysicalDevices(
        _ rawDevices: [AndroidDevice],
        activeSerials: Set<String> = []
    ) -> (visible: [AndroidDevice], duplicatesByKey: [String: [String]]) {
        var groups: [String: [AndroidDevice]] = [:]
        var orderedKeys: [String] = []

        // Track IPs already present as connected Wi-Fi devices so we don't show duplicate Bonjour rows for them.
        let connectedWiFiHosts: Set<String> = Set(rawDevices.compactMap { dev in
            guard dev.connectionKind == .wifi, dev.state == "device",
                  let colon = dev.serial.lastIndex(of: ":") else { return nil }
            return String(dev.serial[..<colon])
        })

        for dev in rawDevices {
            if dev.connectionKind == .bonjour,
               let colon = dev.serial.lastIndex(of: ":") {
                let host = String(dev.serial[..<colon])
                if connectedWiFiHosts.contains(host) {
                    continue
                }
            }

            let key: String
            if let hw = dev.hardwareSerial, !hw.isEmpty {
                key = hw
            } else if dev.connectionKind == .bonjour, let colon = dev.serial.lastIndex(of: ":") {
                key = "bonjour|\(dev.serial[..<colon])"
            } else {
                key = dev.serial
            }
            if groups[key] == nil {
                orderedKeys.append(key)
                groups[key] = [dev]
            } else {
                groups[key]?.append(dev)
            }
        }

        var visible: [AndroidDevice] = []
        var duplicatesByKey: [String: [String]] = [:]

        for key in orderedKeys {
            guard let candidates = groups[key], !candidates.isEmpty else { continue }
            let sorted = candidates.sorted { lhs, rhs in
                let rankL = preferenceRank(lhs, activeSerials: activeSerials)
                let rankR = preferenceRank(rhs, activeSerials: activeSerials)
                if rankL != rankR { return rankL < rankR }
                // For multiple Bonjour entries on the same IP, prefer the higher (newer) ephemeral port.
                return lhs.serial > rhs.serial
            }
            if let primary = sorted.first {
                visible.append(primary)
                if sorted.count > 1 {
                    duplicatesByKey[key] = sorted.dropFirst().map(\.serial)
                }
            }
        }
        return (visible, duplicatesByKey)
    }

    private static func preferenceRank(_ device: AndroidDevice, activeSerials: Set<String>) -> Int {
        if activeSerials.contains(device.serial) { return 0 }
        if device.connectionKind == .wifi && !device.serial.contains("_adb-tls-connect") { return 1 }
        if device.connectionKind == .usb { return 2 }
        if device.connectionKind == .wifi { return 3 }
        return 4
    }

    // MARK: - Private Helpers

    private func startBatteryPolling(for serial: String) {
        batteryTimers[serial]?.invalidate()
        batteryTimers[serial] = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let sess = self.sessions[serial], sess.state.isConnected else { return }
                if let level = await self.adbManager.fetchBatteryLevel(serial: serial) {
                    self.sessionDevices[serial]?.batteryLevel = level
                }
            }
        }
    }

    private func saveDevice(_ device: AndroidDevice) {
        var copy = device
        copy.lastConnectedAt = Date()
        if let idx = savedDevices.firstIndex(where: {
            $0.serial == copy.serial ||
            (copy.hardwareSerial != nil && $0.hardwareSerial == copy.hardwareSerial)
        }) {
            savedDevices[idx] = copy
        } else {
            savedDevices.insert(copy, at: 0)
        }
        persistSavedDevices()
    }

    private func updateSavedDevices(from active: [AndroidDevice]) {
        var changed = false
        for dev in active {
            if let idx = savedDevices.firstIndex(where: {
                $0.serial == dev.serial ||
                (dev.hardwareSerial != nil && $0.hardwareSerial == dev.hardwareSerial)
            }) {
                var updated = savedDevices[idx]
                updated.serial = dev.serial
                updated.hardwareSerial = dev.hardwareSerial ?? updated.hardwareSerial
                updated.name = dev.name
                updated.model = dev.model ?? updated.model
                updated.androidVersion = dev.androidVersion ?? updated.androidVersion
                updated.batteryLevel = dev.batteryLevel ?? updated.batteryLevel
                savedDevices[idx] = updated
                changed = true
            }
        }
        if changed {
            persistSavedDevices()
        }
    }

    private func loadPersistedData() {
        if let data = UserDefaults.standard.data(forKey: Self.savedDevicesKey),
           let decoded = try? JSONDecoder().decode([AndroidDevice].self, from: data) {
            savedDevices = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.configKey),
           let decoded = try? JSONDecoder().decode(MirrorConfig.self, from: data) {
            config = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.customNamesKey),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            customNames = decoded
        }
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configKey)
        }
    }

    private func persistSavedDevices() {
        if let data = try? JSONEncoder().encode(savedDevices) {
            UserDefaults.standard.set(data, forKey: Self.savedDevicesKey)
        }
    }

    private func persistCustomNames() {
        if let data = try? JSONEncoder().encode(customNames) {
            UserDefaults.standard.set(data, forKey: Self.customNamesKey)
        }
    }
}
