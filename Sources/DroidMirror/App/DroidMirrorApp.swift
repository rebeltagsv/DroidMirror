import AppKit
import SwiftUI

@main
struct DroidMirrorApp: App {
    @StateObject private var viewModel = DroidMirrorViewModel()
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    var body: some Scene {
        Window("DroidMirror — Dispositivos", id: "hub") {
            ContentView(viewModel: viewModel)
                .onAppear {
                    appDelegate.viewModel = viewModel
                }
        }
        .defaultSize(width: 620, height: 560)
        .windowStyle(.titleBar)

        WindowGroup("Teléfono Android", id: "mirror", for: String.self) { $serial in
            if let serial {
                MirrorWindowView(viewModel: viewModel, serial: serial)
            } else {
                Text("Selecciona un dispositivo desde DroidMirror.")
                    .padding()
            }
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandMenu("Dispositivo") {
                Button("Inicio") {
                    viewModel.focusedSession?.sendKeyTap(.home)
                }
                .keyboardShortcut("h", modifiers: .command)
                .disabled(viewModel.focusedSession?.state.isConnected != true)

                Button("Atrás") {
                    viewModel.focusedSession?.sendKeyTap(.back)
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(viewModel.focusedSession?.state.isConnected != true)

                Button("Recientes") {
                    viewModel.focusedSession?.sendKeyTap(.appSwitch)
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(viewModel.focusedSession?.state.isConnected != true)

                Divider()

                Button("Apagar / Encender pantalla física") {
                    viewModel.focusedSession?.togglePhysicalScreen()
                }
                .disabled(viewModel.focusedSession?.state.isConnected != true)

                Button("Captura de pantalla") {
                    if let serial = viewModel.focusedSerial {
                        Task { await viewModel.takeScreenshotToMac(serial: serial) }
                    }
                }
                .keyboardShortcut("3", modifiers: [.command, .shift])
                .disabled(viewModel.focusedSession?.state.isConnected != true)
            }
        }

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var viewModel: DroidMirrorViewModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let vm = viewModel else { return }
        Task { @MainActor in
            await vm.disconnectAll()
        }
    }
}
