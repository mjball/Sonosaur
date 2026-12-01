import SwiftUI

/// The content of the menu bar popover: device list, status, refresh, quit.
struct MenuContent: View {
    @ObservedObject var controller: SonosController
    @ObservedObject private var launchAtLogin = LaunchAtLogin.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            bodyContent
            Divider()
            footer
        }
        .frame(width: 280)
        .padding(12)
        // No .task here — SonosController starts discovery at init,
        // so devices are populated before the popover opens.
    }

    // MARK: - Subviews

    private var header: some View {
        HStack(spacing: 6) {
            Text("🦕")
                .font(.title2)
            Text("Sonosaur")
                .font(.headline)
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var bodyContent: some View {
        if controller.isLoading {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Sniffing the swamp…")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            }
            .padding(.vertical, 12)
        } else if let error = controller.errorMessage {
            VStack(alignment: .leading, spacing: 8) {
                Text(error)
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                if controller.localNetworkDenied {
                    Button("Open Privacy & Security") {
                        openPrivacySettings()
                    }
                    .font(.subheadline)
                }
            }
            .padding(.vertical, 12)
        } else if controller.devices.isEmpty {
            Text("No devices yet — hit Refresh.")
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .padding(.vertical, 12)
        } else {
            ForEach(controller.devices) { device in
                DeviceRow(device: device, controller: controller)
                if device.id != controller.devices.last?.id {
                    Divider()
                }
            }
        }
    }

    /// There's no documented link straight to the Local Network list, so open Privacy & Security.
    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(url)
        }
    }

    private var footer: some View {
        HStack {
            Button("Refresh") {
                Task { await controller.refresh() }
            }
            .disabled(controller.isLoading)

            Spacer()

            Toggle("Launch at login", isOn: $launchAtLogin.isEnabled)
                .toggleStyle(.checkbox)
                .font(.subheadline)
                .help("Start Sonosaur automatically when you log in")

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
        .padding(.top, 8)
        .font(.subheadline)
    }
}
