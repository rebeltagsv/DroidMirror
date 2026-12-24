import AppKit
import SwiftUI

struct MirrorWindowView: View {
    @ObservedObject var viewModel: DroidMirrorViewModel
    let serial: String

    @ObservedObject private var session: ScrcpySession
    @State private var showControls = false
    @State private var showAppsPopover = false
    @State private var showSettingsSheet = false
    @State private var showRenameSheet = false
    @State private var renameInput = ""
    @State private var isDragTargeted = false
    @State private var hostWindow: NSWindow?
    @State private var lastFittedAspect: CGFloat?

    @Environment(\.dismiss) private var dismiss

    private let sidebarWidth: CGFloat = 216
    private let sidebarSpacing: CGFloat = 12
    private var panelDeltaWidth: CGFloat { sidebarWidth + sidebarSpacing }

    init(viewModel: DroidMirrorViewModel, serial: String) {
        self.viewModel = viewModel
        self.serial = serial
        self._session = ObservedObject(wrappedValue: viewModel.session(for: serial))
    }

    private var deviceInfo: AndroidDevice? {
        viewModel.sessionDevices[serial]
            ?? viewModel.devices.first(where: { $0.serial == serial })
            ?? viewModel.savedDevices.first(where: { $0.serial == serial })
    }

    private var displayTitle: String {
        let fallback = !session.stats.deviceDisplayName.isEmpty
            ? session.stats.deviceDisplayName
            : (deviceInfo?.name ?? serial)
        return viewModel.displayName(forSerial: serial, fallback: fallback)
    }

    var body: some View {
        VStack(spacing: 0) {
            compactHeader
            Divider()

            if let warning = session.controlWarning {
                HStack(spacing: 8) {
                    Label(warning, systemImage: "exclamationmark.shield.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Spacer()
                    Button("OK") { session.controlWarning = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
            }

            HStack(spacing: showControls ? sidebarSpacing : 0) {
                phoneStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showControls {
                    controlSidebar
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(
            WindowAccessor(
                onResolve: { window in
                    if hostWindow !== window {
                        hostWindow = window
                        configureCompactInitialSize(for: window)
                    }
                },
                onBecomeKey: {
                    viewModel.setFocusedSession(serial: serial)
                }
            )
        )
        .frame(minWidth: showControls ? 490 : 270, minHeight: 480)
        .navigationTitle(displayTitle)
        .onChange(of: session.stats.videoWidth) { _, _ in
            adjustWindowAspectIfNeeded()
        }
        .onChange(of: session.stats.videoHeight) { _, _ in
            adjustWindowAspectIfNeeded()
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
        .sheet(isPresented: $showRenameSheet) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Cambiar nombre del teléfono")
                    .font(.headline)
                TextField("Ej. Xiaomi Trabajo, Teléfono 2…", text: $renameInput)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        viewModel.renameDevice(serial: serial, to: renameInput)
                        showRenameSheet = false
                    }
                HStack {
                    Button("Restaurar") {
                        viewModel.renameDevice(serial: serial, to: "")
                        showRenameSheet = false
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Button("Cancelar") { showRenameSheet = false }
                    Button("Guardar") {
                        viewModel.renameDevice(serial: serial, to: renameInput)
                        showRenameSheet = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
        .task {
            viewModel.setFocusedSession(serial: serial)
            await viewModel.startMirrorSession(for: serial)
        }
        .onDisappear {
            Task { @MainActor in
                await viewModel.disconnectSession(serial: serial)
            }
        }
    }

    // MARK: - Compact Header

    private var compactHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)

            Text(displayTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)

            if let bat = deviceInfo?.batteryLevel {
                Text("\(bat)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if showControls && session.stats.videoWidth > 0 {
                Text("\(session.stats.currentFPS) FPS")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                toggleControlsPanel()
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 22)
            }
            .buttonStyle(.bordered)
            .tint(showControls ? .accentColor : .secondary)
            .help(showControls ? "Ocultar controles" : "Mostrar controles")

            Button {
                Task {
                    await viewModel.disconnectSession(serial: serial)
                    dismiss()
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Desconectar y cerrar")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var statusColor: Color {
        switch session.state {
        case .streaming: return .green
        case .connecting: return .orange
        case .failed: return .red
        case .idle: return .gray
        }
    }

    // MARK: - Phone Stage

    private var phoneStage: some View {
        GeometryReader { geo in
            let fitted = fitSize(
                aspectRatio: currentAspectRatio,
                maxWidth: geo.size.width,
                maxHeight: geo.size.height
            )

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.black)
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 5)

                PhoneScreenView(
                    session: session,
                    isDragTargeted: $isDragTargeted,
                    onFilesDropped: { urls in
                        Task { await viewModel.handleDroppedOrSelectedFiles(urls, serial: serial) }
                    }
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(5)

                if case let .connecting(msg) = session.state {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                } else if case let .failed(err) = session.state {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.title2)
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                        Button("Reintentar") {
                            Task { await viewModel.startMirrorSession(for: serial) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(16)
                    .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14))
                    .padding(16)
                }

                if isDragTargeted {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.blue.opacity(0.28))
                        .overlay(
                            VStack(spacing: 6) {
                                Image(systemName: "arrow.down.doc.fill")
                                    .font(.title)
                                Text("Suelta para enviar o instalar (.apk)")
                                    .font(.caption.bold())
                            }
                            .foregroundStyle(.white)
                        )
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: fitted.width, height: fitted.height)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    // MARK: - Toggleable Right Control Drawer

    private var controlSidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 12) {
                HStack {
                    if session.stats.videoWidth > 0 {
                        Text("\(session.stats.videoWidth)×\(session.stats.videoHeight)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        renameInput = viewModel.customNames[serial] ?? displayTitle
                        showRenameSheet = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Cambiar nombre del teléfono")
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .help("Ajustes de transmisión")
                }

                VStack(spacing: 7) {
                    Text("Pantalla y energía")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)

                    controlButton(
                        title: session.stats.physicalScreenOff ? "Encender pantalla" : "Apagar pantalla física",
                        icon: session.stats.physicalScreenOff ? "sun.max.fill" : "moon.fill",
                        tint: session.stats.physicalScreenOff ? .yellow : .primary
                    ) {
                        session.togglePhysicalScreen()
                    }

                    controlButton(title: "Bloquear / Despertar", icon: "power") {
                        session.sendKeyTap(.power)
                    }

                    controlButton(title: "Rotar pantalla", icon: "rotate.right") {
                        session.send(.rotateDevice)
                    }
                }

                Divider()

                VStack(spacing: 7) {
                    Text("Audio y sistema")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        compactIconButton(icon: "speaker.minus.fill", help: "Bajar volumen") {
                            session.sendKeyTap(.volumeDown)
                        }
                        compactIconButton(icon: "speaker.slash.fill", help: "Silenciar") {
                            session.sendKeyTap(.volumeMute)
                        }
                        compactIconButton(icon: "speaker.plus.fill", help: "Subir volumen") {
                            session.sendKeyTap(.volumeUp)
                        }
                    }

                    HStack(spacing: 6) {
                        compactIconButton(icon: "backward.fill", help: "Anterior") {
                            session.sendKeyTap(.mediaPrevious)
                        }
                        compactIconButton(icon: "playpause.fill", help: "Play / Pausa") {
                            session.sendKeyTap(.mediaPlayPause)
                        }
                        compactIconButton(icon: "forward.fill", help: "Siguiente") {
                            session.sendKeyTap(.mediaNext)
                        }
                    }

                    controlButton(title: "Notificaciones", icon: "bell.badge") {
                        session.send(.expandNotificationPanel)
                    }

                    controlButton(title: "Ajustes rápidos", icon: "switch.2") {
                        session.send(.expandSettingsPanel)
                    }
                }

                Divider()

                VStack(spacing: 7) {
                    Text("Productividad")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)

                    controlButton(title: "Abrir App", icon: "square.grid.2x2") {
                        showAppsPopover = true
                    }
                    .popover(isPresented: $showAppsPopover) {
                        AppLauncherPopover(viewModel: viewModel, serial: serial)
                    }

                    controlButton(title: "Enviar archivo / APK", icon: "paperplane") {
                        viewModel.pickAndSendFiles(serial: serial)
                    }

                    controlButton(title: "Captura de pantalla", icon: "camera") {
                        Task { await viewModel.takeScreenshotToMac(serial: serial) }
                    }

                    controlButton(title: "Pegar portapapeles", icon: "doc.on.clipboard") {
                        session.syncMacClipboardToAndroid(paste: true)
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    compactIconButton(icon: "chevron.backward", help: "Atrás (⌘⌫)") {
                        session.sendKeyTap(.back)
                    }
                    compactIconButton(icon: "circle", help: "Inicio (⌘H)") {
                        session.sendKeyTap(.home)
                    }
                    compactIconButton(icon: "square", help: "Recientes (⌘S)") {
                        session.sendKeyTap(.appSwitch)
                    }
                }
                .padding(6)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(width: sidebarWidth)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func controlButton(
        title: String,
        icon: String,
        tint: Color = .primary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                    .frame(width: 16)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
    }

    private func compactIconButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption)
                .frame(maxWidth: .infinity, minHeight: 22)
        }
        .buttonStyle(.bordered)
        .help(help)
    }

    // MARK: - Compact Window Sizing

    private var currentAspectRatio: CGFloat {
        let w = session.stats.videoWidth
        let h = session.stats.videoHeight
        guard w > 0, h > 0 else { return 9.0 / 20.0 }
        return CGFloat(w) / CGFloat(h)
    }

    private func fitSize(aspectRatio: CGFloat, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        guard maxWidth > 0, maxHeight > 0 else { return CGSize(width: 320, height: 700) }
        if maxWidth / maxHeight > aspectRatio {
            let h = maxHeight
            return CGSize(width: h * aspectRatio, height: h)
        } else {
            let w = maxWidth
            return CGSize(width: w, height: w / aspectRatio)
        }
    }

    private func toggleControlsPanel() {
        let nextShow = !showControls
        withAnimation(.easeInOut(duration: 0.18)) {
            showControls = nextShow
        }
        if let window = hostWindow {
            let currentSize = window.contentLayoutRect.size
            let targetWidth = max(nextShow ? 490 : 270, currentSize.width + (nextShow ? panelDeltaWidth : -panelDeltaWidth))
            var frame = window.frame
            let delta = targetWidth - currentSize.width
            frame.size.width += delta
            if let screenFrame = window.screen?.visibleFrame {
                if frame.maxX > screenFrame.maxX {
                    frame.origin.x = max(screenFrame.minX, screenFrame.maxX - frame.width)
                }
            }
            window.setFrame(frame, display: true, animate: true)
        }
    }

    private func configureCompactInitialSize(for window: NSWindow) {
        let screenHeight = window.screen?.visibleFrame.height ?? 900
        let targetHeight = min(760, max(540, floor(screenHeight * 0.80)))
        let phoneStageHeight = targetHeight - 54 // header + padding
        let phoneStageWidth = floor(phoneStageHeight * currentAspectRatio)
        let targetWidth = phoneStageWidth + 26 + (showControls ? panelDeltaWidth : 0)
        window.setContentSize(NSSize(width: targetWidth, height: targetHeight))
        lastFittedAspect = currentAspectRatio
    }

    private func adjustWindowAspectIfNeeded() {
        guard let window = hostWindow, session.stats.videoWidth > 0, session.stats.videoHeight > 0 else { return }
        let aspect = currentAspectRatio
        if let prev = lastFittedAspect, abs(prev - aspect) < 0.01 {
            return
        }
        lastFittedAspect = aspect

        let currentSize = window.contentLayoutRect.size
        let stageHeight = max(420, currentSize.height - 54)
        let stageWidth = floor(stageHeight * aspect)
        let newWidth = stageWidth + 26 + (showControls ? panelDeltaWidth : 0)
        window.setContentSize(NSSize(width: max(showControls ? 490 : 270, newWidth), height: currentSize.height))
    }
}

/// Bridges the underlying `NSWindow` for compact aspect-ratio sizing and key-window focus tracking.
private struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow) -> Void
    var onBecomeKey: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBecomeKey: onBecomeKey)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.observe(window)
                onResolve(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onBecomeKey = onBecomeKey
        DispatchQueue.main.async {
            if let window = nsView.window {
                context.coordinator.observe(window)
                onResolve(window)
            }
        }
    }

    final class Coordinator: NSObject {
        var onBecomeKey: () -> Void
        private weak var observedWindow: NSWindow?

        init(onBecomeKey: @escaping () -> Void) {
            self.onBecomeKey = onBecomeKey
        }

        func observe(_ window: NSWindow) {
            guard observedWindow !== window else { return }
            NotificationCenter.default.removeObserver(self)
            observedWindow = window
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidBecomeKey),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
        }

        @objc private func windowDidBecomeKey() {
            onBecomeKey()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
