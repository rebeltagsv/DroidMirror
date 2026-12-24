import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: DroidMirrorViewModel

    var body: some View {
        Form {
            Section("Calidad de video por Wi-Fi") {
                Picker("Resolución máxima", selection: $viewModel.config.maxSize) {
                    Text("720p (Ultra rápido)").tag(1280)
                    Text("1080p / 1600p (Recomendado)").tag(1600)
                    Text("Alta (2048p)").tag(2048)
                    Text("Nativa del teléfono").tag(0)
                }

                Picker("FPS máximos", selection: $viewModel.config.maxFPS) {
                    Text("30 FPS (Ahorro Wi-Fi)").tag(30)
                    Text("60 FPS (Fluido)").tag(60)
                    Text("90 FPS").tag(90)
                    Text("120 FPS").tag(120)
                }

                Stepper(
                    "Bitrate de video: \(viewModel.config.bitRateMbps) Mbps",
                    value: $viewModel.config.bitRateMbps,
                    in: 2...24,
                    step: 2
                )
            }

            Section("Comportamiento y comodidad") {
                Toggle("Mantener teléfono despierto al controlar", isOn: $viewModel.config.stayAwake)
                Toggle("Apagar pantalla física al conectar (ahorra batería)", isOn: $viewModel.config.turnScreenOffOnConnect)
                Toggle("Bloquear teléfono al cerrar DroidMirror", isOn: $viewModel.config.powerOffOnClose)
                Toggle("Sincronizar portapapeles Mac ↔ Android", isOn: $viewModel.config.syncClipboard)
                Toggle("Mostrar toques visuales en pantalla", isOn: $viewModel.config.showTouches)
            }

            Section("Diagnóstico del motor") {
                LabeledContent("ADB") {
                    if let path = viewModel.adbPathAvailable {
                        Text(path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No detectado")
                            .foregroundStyle(.red)
                    }
                }
                LabeledContent("scrcpy-server") {
                    if let url = ScrcpySession.resolveScrcpyServerURL() {
                        Text("\(url.lastPathComponent) (v\(ScrcpyProtocol.serverVersion))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Falta en Resources")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 410)
    }
}
