import SwiftUI

public struct ContentView: View {
    @ObservedObject var viewModel: DroidMirrorViewModel
    @Environment(\.openWindow) private var openWindow

    @State private var showPairingSheet = false
    @State private var showSettingsSheet = false
    @State private var renamingDevice: AndroidDevice?
    @State private var renameInput = ""
    @State private var showDeleteAllConfirm = false

    public init(viewModel: DroidMirrorViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            hubHeader

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if viewModel.adbPathAvailable == nil {
                        missingADBCard
                    }

                    statusBanners

                    detectedDevicesSection

                    if !viewModel.savedDevices.isEmpty {
                        savedDevicesSection
                    }

                    quickTipsCard
                }
                .padding(20)
            }
        }
        .frame(minWidth: 560, minHeight: 500)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showPairingSheet) {
            WirelessPairingSheet(viewModel: viewModel, bonjour: viewModel.bonjourService)
        }
        .sheet(isPresented: $showSettingsSheet) {
            VStack(spacing: 0) {
                SettingsView(viewModel: viewModel)
                HStack {
                    Spacer()
                    Button("Listo") { showSettingsSheet = false }
                        .buttonStyle(.borderedProminent)
                        .padding([.trailing, .bottom], 16)
                }
            }
        }
        .sheet(item: $renamingDevice) { device in
            renameDeviceSheet(device: device)
        }
        .confirmationDialog(
            "¿Desconectar y borrar todos los dispositivos?",
            isPresented: $showDeleteAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Desconectar y borrar todos", role: .destructive) {
                Task { await viewModel.forgetAllDevices() }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Se cerrarán las ventanas activas, se desconectarán los dispositivos Wi-Fi de ADB y se limpiará la lista de recientes y nombres guardados.")
        }
        .onAppear {
            viewModel.startDiscovery()
        }
    }

    private var hubHeader: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 40, height: 40)
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("DroidMirror")
                    .font(.title3.bold())
                Text("Controla uno o varios Android por Wi-Fi en ventanas compactas")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                Task { await viewModel.refreshDevices(enrich: true) }
            } label: {
                Label("Buscar", systemImage: "arrow.clockwise")
            }
            .disabled(viewModel.isRefreshingDevices)

            Button {
                showPairingSheet = true
            } label: {
                Label("Vincular Wi-Fi", systemImage: "qrcode")
            }
            .buttonStyle(.borderedProminent)

            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Preferencias")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var missingADBCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.title2)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("ADB no encontrado")
                    .font(.headline)
                Text("Instala Android Platform Tools (`brew install android-platform-tools`) o empaqueta `adb` dentro de DroidMirror.app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private var statusBanners: some View {
        if let err = viewModel.errorBanner {
            HStack {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
                Spacer()
                Button("Cerrar") { viewModel.errorBanner = nil }
                    .buttonStyle(.borderless)
            }
            .padding(12)
            .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }

        if let msg = viewModel.statusBanner {
            HStack {
                Label(msg, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
                Spacer()
                Button("Cerrar") { viewModel.statusBanner = nil }
                    .buttonStyle(.borderless)
            }
            .padding(12)
            .background(Color.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var detectedDevicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Dispositivos disponibles")
                    .font(.headline)
                if viewModel.isRefreshingDevices {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                let activeCount = viewModel.sessions.values.filter { $0.state.isConnected }.count
                if activeCount > 0 {
                    Text("\(activeCount) activo\(activeCount == 1 ? "" : "s")")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.green.opacity(0.14), in: Capsule())
                }
                if !viewModel.devices.isEmpty || !viewModel.savedDevices.isEmpty {
                    Button(role: .destructive) {
                        showDeleteAllConfirm = true
                    } label: {
                        Label("Borrar todos", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if viewModel.devices.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Ningún Android conectado todavía")
                        .font(.headline)
                    Text("Activa **Depuración inalámbrica** en tu Android o pulsa **\"Vincular Wi-Fi\"** para conectarlo sin cables.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                    Button("Vincular nuevo teléfono por Wi-Fi") {
                        showPairingSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                ForEach(viewModel.devices) { device in
                    deviceRow(device)
                }
            }
        }
    }

    private func deviceRow(_ device: AndroidDevice) -> some View {
        let isActive = viewModel.isDeviceMirroring(device.serial)

        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(device.connectionKind == .usb ? Color.orange.opacity(0.15) : Color.blue.opacity(0.15))
                    .frame(width: 42, height: 42)
                Image(systemName: device.connectionKind == .usb ? "cable.connector" : "wifi")
                    .font(.title3)
                    .foregroundStyle(device.connectionKind == .usb ? .orange : .blue)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(viewModel.displayName(for: device))
                        .font(.headline)
                    Button {
                        renameInput = viewModel.displayName(for: device)
                        renamingDevice = device
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Cambiar nombre del teléfono")
                    Text(device.connectionKind.label)
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                    if isActive {
                        Text("Abierto")
                            .font(.caption2.bold())
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                }

                HStack(spacing: 10) {
                    let resolvedName = viewModel.displayName(for: device)
                    if resolvedName != device.name {
                        Text(device.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(device.serial)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    if let ver = device.androidVersion {
                        Text("Android \(ver)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let bat = device.batteryLevel {
                        Label("\(bat)%", systemImage: "battery.75")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if device.isUnauthorized {
                Text("Acepta la depuración en tu teléfono")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                if device.connectionKind == .usb {
                    Button("Pasar a Wi-Fi") {
                        Task { await viewModel.convertUSBToWiFi(device: device) }
                    }
                    .buttonStyle(.bordered)
                }

                if isActive {
                    Button("Mostrar") {
                        openWindow(id: "mirror", value: device.serial)
                    }
                    .buttonStyle(.bordered)

                    Button("Desconectar") {
                        Task { await viewModel.disconnectSession(serial: device.serial) }
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                } else {
                    if device.connectionKind == .wifi || device.connectionKind == .bonjour {
                        Button {
                            Task { await viewModel.forgetAndDisconnectDevice(device) }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.bordered)
                        .help("Desconectar y quitar de la lista")
                    }

                    Button("Controlar") {
                        Task {
                            if let prepared = await viewModel.prepareDeviceForMirror(device) {
                                openWindow(id: "mirror", value: prepared.serial)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var savedDevicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recientes")
                .font(.headline)
            ForEach(viewModel.savedDevices) { saved in
                HStack {
                    Image(systemName: "smartphone")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.displayName(for: saved))
                            .font(.subheadline.weight(.medium))
                        Text(saved.serial)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        renameInput = viewModel.displayName(for: saved)
                        renamingDevice = saved
                    } label: {
                        Image(systemName: "pencil")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Cambiar nombre")
                    Button("Reconectar") {
                        Task {
                            try? await viewModel.connectManualEndpoint(saved.serial)
                            if let dev = viewModel.devices.first(where: { $0.serial == saved.serial }),
                               let prepared = await viewModel.prepareDeviceForMirror(dev) {
                                openWindow(id: "mirror", value: prepared.serial)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        viewModel.removeSavedDevice(saved)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var quickTipsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Multi-teléfono y atajos:")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text("• Puedes pulsar **Controlar** en varios teléfonos para abrir **múltiples ventanas a la vez**.\n• En cada teléfono, usa el botón **≡** arriba a la derecha para mostrar u ocultar la barra de controles.\n• **Clic derecho**: Atrás · **⌘H**: Inicio · **⌘⌫**: Atrás · **⌘S**: Recientes · **Arrastrar archivo o .apk**: envía o instala.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func renameDeviceSheet(device: AndroidDevice) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nombre del dispositivo")
                .font(.headline)
            Text("Asigna un apodo para identificar fácilmente este teléfono (\(device.serial)).")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Ej. Xiaomi Trabajo, Teléfono 2…", text: $renameInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    viewModel.renameDevice(serial: device.serial, to: renameInput)
                    renamingDevice = nil
                }

            HStack {
                Button("Restaurar original") {
                    viewModel.renameDevice(serial: device.serial, to: "")
                    renamingDevice = nil
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Cancelar") {
                    renamingDevice = nil
                }
                .keyboardShortcut(.cancelAction)

                Button("Guardar") {
                    viewModel.renameDevice(serial: device.serial, to: renameInput)
                    renamingDevice = nil
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
