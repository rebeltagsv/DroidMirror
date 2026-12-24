import SwiftUI

struct AppLauncherPopover: View {
    @ObservedObject var viewModel: DroidMirrorViewModel
    let serial: String
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss

    private var apps: [InstalledApp] {
        viewModel.installedAppsBySerial[serial] ?? []
    }

    private var filteredApps: [InstalledApp] {
        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            return apps
        }
        return apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText) ||
            $0.packageName.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Aplicaciones instaladas")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await viewModel.loadInstalledApps(serial: serial) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Actualizar lista")
            }

            TextField("Buscar app o paquete…", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if viewModel.isLoadingApps {
                HStack {
                    Spacer()
                    ProgressView("Cargando apps…")
                        .padding(.vertical, 24)
                    Spacer()
                }
            } else if filteredApps.isEmpty {
                Text("No se encontraron aplicaciones.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                List(filteredApps) { app in
                    Button {
                        Task {
                            await viewModel.launchApp(app, serial: serial)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Image(systemName: "app.fill")
                                .foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName)
                                    .font(.callout.weight(.medium))
                                Text(app.packageName)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.forward.app")
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .frame(height: 260)
            }
        }
        .padding(14)
        .frame(width: 310)
        .task {
            if apps.isEmpty {
                await viewModel.loadInstalledApps(serial: serial)
            }
        }
    }
}
