import CoreImage.CIFilterBuiltins
import SwiftUI

struct WirelessPairingSheet: View {
    @ObservedObject var viewModel: DroidMirrorViewModel
    @ObservedObject var bonjour: BonjourDiscoveryService
    @Environment(\.dismiss) private var dismiss

    enum PairingTab: String, CaseIterable, Identifiable {
        case qr = "Código QR"
        case code = "Código 6 dígitos"
        case manual = "IP / USB → Wi-Fi"

        var id: String { rawValue }
    }

    @State private var selectedTab: PairingTab = .code
    @State private var host: String = ""
    @State private var portText: String = ""
    @State private var pairingCode: String = ""
    @State private var awaitingConnectPortAfterPair = false
    @State private var connectPortText: String = ""
    @State private var manualEndpoint: String = ""
    @State private var isBusy = false
    @State private var feedbackMessage: String?
    @State private var errorMessage: String?

    @State private var adbMDNSPairingServices: [DiscoveredBonjourService] = []
    @State private var qrServiceName: String = "studio-\(Int.random(in: 100000...999999))"
    @State private var qrPassword: String = String(format: "%06d", Int.random(in: 0...999999))
    @State private var qrAttemptedServices: Set<String> = []

    private let ciContext = CIContext()

    private var allPairingServices: [DiscoveredBonjourService] {
        var byKey: [String: DiscoveredBonjourService] = [:]
        for s in bonjour.pairingServices {
            byKey["\(s.name)|\(s.endpointDisplay ?? "")"] = s
        }
        for s in adbMDNSPairingServices {
            byKey["\(s.name)|\(s.endpointDisplay ?? "")"] = s
        }
        return byKey.values.sorted { $0.name < $1.name }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Vincular Android por Wi-Fi")
                        .font(.title2.bold())
                    Text("Sin cables en Android 11 o superior. Ambos dispositivos deben estar en la misma red Wi-Fi.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cerrar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            instructionsBox

            Picker("Método de vinculación", selection: $selectedTab) {
                ForEach(PairingTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            Group {
                switch selectedTab {
                case .qr:
                    qrTabContent
                case .code:
                    codeTabContent
                case .manual:
                    manualTabContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let feedbackMessage {
                Label(feedbackMessage, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
        .padding(22)
        .frame(width: 560)
        .onChange(of: bonjour.pairingServices) { _, _ in
            handlePairingServicesUpdate(allPairingServices)
        }
        .task {
            await pollADBMDNSLoop()
        }
    }

    private var instructionsBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("En tu teléfono Android:")
                .font(.caption.bold())
            Text("1. **Ajustes → Opciones de desarrollador → Depuración inalámbrica**.\n2. Para vincular uno nuevo, toca **\"Vincular dispositivo con código de vinculación\"** (o **con código QR**).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private var qrTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                VStack(spacing: 8) {
                    if let qrImage = generateQRImage(payload: "WIFI:T:ADB;S:\(qrServiceName);P:\(qrPassword);;") {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 184, height: 184)
                            .padding(14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                    }
                    Button("Regenerar QR") {
                        qrServiceName = "studio-\(Int.random(in: 100000...999999))"
                        qrPassword = String(format: "%06d", Int.random(in: 0...999999))
                        qrAttemptedServices.removeAll()
                        errorMessage = nil
                        feedbackMessage = nil
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Escanea desde Depuración inalámbrica")
                        .font(.headline)
                    Text("⚠️ No uses la Cámara normal: escanea desde **Depuración inalámbrica → Vincular dispositivo con código QR**.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Esperando señal del teléfono (\(qrServiceName))…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("¿Tu Wi-Fi bloquea el QR automático?")
                            .font(.caption.bold())
                        Button("Usar código de 6 dígitos (funciona siempre)") {
                            selectedTab = .code
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            if !allPairingServices.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Servicios de vinculación detectados en tu Wi-Fi:")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    ForEach(allPairingServices) { service in
                        HStack {
                            Image(systemName: "wifi")
                                .foregroundStyle(.blue)
                            Text("\(service.name) — \(service.endpointDisplay ?? "resolviendo IP…")")
                                .font(.caption.monospaced())
                            Spacer()
                            if let host = service.host, let port = service.port {
                                Button("Vincular") {
                                    Task { await attemptQRPair(service: service, host: host, port: port) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(6)
                        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var codeTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if awaitingConnectPortAfterPair {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Paso 2: Conectar a tu teléfono (\(host))")
                        .font(.headline)
                    Text("Tu teléfono ya quedó vinculado, pero tu red Wi-Fi no lo anunció automáticamente. En tu Android, regresa un paso atrás a la pantalla principal de **Depuración inalámbrica** y copia el puerto que aparece debajo de **\"Dirección IP y puerto\"** (es distinto al puerto de vinculación):")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("IP")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("192.168.1.50", text: $host)
                                .textFieldStyle(.roundedBorder)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Puerto de conexión")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("ej. 41235", text: $connectPortText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 120)
                        }
                    }

                    HStack {
                        Button("Volver a Paso 1") {
                            awaitingConnectPortAfterPair = false
                            errorMessage = nil
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button {
                            Task { await performPostPairConnect() }
                        } label: {
                            if isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Conectar y agregar al listado")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy || host.trimmingCharacters(in: .whitespaces).isEmpty || Int(connectPortText.trimmingCharacters(in: .whitespaces)) == nil)
                    }
                }
                .padding(12)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else {
                if !allPairingServices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Teléfonos listos para vincular detectados:")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ForEach(allPairingServices) { service in
                            HStack {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(.blue)
                                Text(service.endpointDisplay ?? service.name)
                                    .font(.callout.monospaced())
                                Spacer()
                                Button("Autocompletar") {
                                    if let h = service.host { host = h }
                                    if let p = service.port { portText = "\(p)" }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(8)
                            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                Text("Paso 1: Toca **\"Vincular dispositivo con código de vinculación\"** en tu teléfono y copia los datos:")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Dirección IP")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("192.168.1.50", text: $host)
                            .textFieldStyle(.roundedBorder)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Puerto")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("37123", text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Código (6 dígitos)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("123456", text: $pairingCode)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        Task { await performCodePairing() }
                    } label: {
                        if isBusy {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Vincular por Wi-Fi")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || host.isEmpty || Int(portText) == nil || pairingCode.count < 4)
                }
            }
        }
    }

    private var manualTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Conectar a IP y puerto conocidos")
                    .font(.headline)
                Text("Si tu teléfono ya fue vinculado antes, ingresa su **Dirección IP y puerto** (el que aparece en la pantalla principal de *Depuración inalámbrica*).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("192.168.1.50:41235", text: $manualEndpoint)
                        .textFieldStyle(.roundedBorder)
                    Button("Conectar") {
                        Task { await performManualConnect() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || manualEndpoint.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("¿Android 10 o inferior? Activar Wi-Fi desde USB")
                    .font(.headline)
                let usbDevices = viewModel.devices.filter { $0.connectionKind == .usb && $0.state == "device" }
                if usbDevices.isEmpty {
                    Text("Conecta el teléfono brevemente por cable USB para habilitar el modo Wi-Fi (puerto 5555) y luego podrás desconectarlo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(usbDevices) { dev in
                        HStack {
                            Label(dev.name, systemImage: "cable.connector")
                            Spacer()
                            Button("Activar Wi-Fi y desconectar cable") {
                                Task {
                                    await viewModel.convertUSBToWiFi(device: dev)
                                    dismiss()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func pollADBMDNSLoop() async {
        while !Task.isCancelled {
            if let services = try? await viewModel.adbManager.listMDNSServices() {
                let pairingOnly = services.filter { $0.kind == .pairing }
                adbMDNSPairingServices = pairingOnly
                handlePairingServicesUpdate(allPairingServices)
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func performCodePairing() async {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)) else { return }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        isBusy = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isBusy = false }

        do {
            _ = try await viewModel.pairWirelessDevice(host: cleanHost, port: port, code: pairingCode)
            // Wait briefly to see if mDNS auto-discovers the connect endpoint for this host.
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await viewModel.refreshDevices(enrich: true)

            let appeared = viewModel.devices.contains { dev in
                dev.serial.hasPrefix("\(cleanHost):") && dev.state == "device"
            }

            if appeared {
                feedbackMessage = "¡Vinculado y conectado con éxito!"
                try? await Task.sleep(nanoseconds: 700_000_000)
                dismiss()
            } else if let connectService = bonjour.connectServices.first(where: { $0.host == cleanHost }),
                      let ep = connectService.endpointDisplay {
                try await viewModel.connectManualEndpoint(ep)
                feedbackMessage = "¡Vinculado y conectado en \(ep)!"
                try? await Task.sleep(nanoseconds: 700_000_000)
                dismiss()
            } else {
                feedbackMessage = "¡Vinculado! Falta un paso para que aparezca en el listado:"
                awaitingConnectPortAfterPair = true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performPostPairConnect() async {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPort = connectPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty, let portNum = Int(cleanPort) else { return }
        isBusy = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isBusy = false }

        do {
            try await viewModel.connectManualEndpoint("\(cleanHost):\(portNum)")
            feedbackMessage = "¡Conectado a \(cleanHost):\(portNum)!"
            try? await Task.sleep(nanoseconds: 700_000_000)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func performManualConnect() async {
        isBusy = true
        errorMessage = nil
        feedbackMessage = nil
        defer { isBusy = false }

        do {
            try await viewModel.connectManualEndpoint(manualEndpoint)
            feedbackMessage = "Conectado a \(manualEndpoint)."
            try? await Task.sleep(nanoseconds: 700_000_000)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handlePairingServicesUpdate(_ services: [DiscoveredBonjourService]) {
        guard selectedTab == .qr, !isBusy else { return }
        for service in services {
            guard service.name == qrServiceName || service.name.contains(qrServiceName),
                  let host = service.host,
                  let port = service.port,
                  !qrAttemptedServices.contains(service.id) else {
                continue
            }
            qrAttemptedServices.insert(service.id)
            Task {
                await attemptQRPair(service: service, host: host, port: port)
            }
            break
        }
    }

    private func attemptQRPair(service: DiscoveredBonjourService, host: String, port: Int) async {
        isBusy = true
        errorMessage = nil
        do {
            _ = try await viewModel.pairWirelessDevice(host: host, port: port, code: qrPassword)
            feedbackMessage = "¡QR vinculado automáticamente con \(host):\(port)!"
            try? await Task.sleep(nanoseconds: 800_000_000)
            dismiss()
        } catch {
            errorMessage = "Error al vincular por QR (\(host):\(port)): \(error.localizedDescription)"
        }
        isBusy = false
    }

    private func generateQRImage(payload: String) -> NSImage? {
        let qrFilter = CIFilter.qrCodeGenerator()
        qrFilter.message = Data(payload.utf8)
        qrFilter.correctionLevel = "M"
        guard let outputImage = qrFilter.outputImage else { return nil }

        let colorFilter = CIFilter.falseColor()
        colorFilter.inputImage = outputImage
        colorFilter.color0 = CIColor.black
        colorFilter.color1 = CIColor.white
        guard let colored = colorFilter.outputImage else { return nil }

        let scaled = colored.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 220, height: 220))
    }
}
