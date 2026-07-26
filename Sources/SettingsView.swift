import SwiftUI

// MARK: - Settings View

struct SettingsView: View {
    @ObservedObject var appState = AppState.shared
    @State private var isShowingConnectSheet = false

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 28))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("FilenMount Settings")
                        .font(.headline)
                    Text("Version 1.1")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.bottom, 5)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 16) {
                    GroupBox(label: Text("Account").font(.headline)) {
                        HStack {
                            if appState.isConfigured {
                                Image(systemName: "person.crop.circle.fill")
                                    .foregroundColor(.green)
                                    .font(.title2)
                                VStack(alignment: .leading) {
                                    Text(appState.accountEmail)
                                        .fontWeight(.semibold)
                                    Text("Connected")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("Disconnect") {
                                    appState.disconnectAccount()
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                            } else {
                                Image(systemName: "person.crop.circle.badge.xmark")
                                    .foregroundColor(.secondary)
                                    .font(.title2)
                                VStack(alignment: .leading) {
                                    Text("Not connected")
                                        .fontWeight(.semibold)
                                    Text("Configure your Filen account to mount")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("Connect") {
                                    isShowingConnectSheet = true
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                    }

                    GroupBox(label: Text("rclone Engine").font(.headline)) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Status:")
                                    .fontWeight(.medium)
                                Spacer()
                                if appState.rcloneAvailable {
                                    Text(appState.rcloneIsManaged ? "Bundled (\(appState.rcloneVersion))" : "System (\(appState.rcloneVersion))")
                                        .foregroundColor(.secondary)
                                } else {
                                    Text("Not Found")
                                        .foregroundColor(.red)
                                        .bold()
                                }
                            }

                            if appState.isDownloadingRclone {
                                VStack(spacing: 4) {
                                    ProgressView(value: appState.downloadProgress, total: 1.0)
                                    Text(String(format: "Downloading: %.0f%%", appState.downloadProgress * 100))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.top, 4)
                            } else {
                                if appState.rcloneIsManaged {
                                    HStack(spacing: 8) {
                                        Button("Open in Finder") {
                                            AppState.shared.openRcloneLocation()
                                        }
                                        .buttonStyle(.bordered)

                                        Button("Uninstall") {
                                            AppState.shared.uninstallRclone()
                                        }
                                        .buttonStyle(.bordered)
                                        .tint(.red)
                                    }
                                    .padding(.top, 4)
                                } else {
                                    Button(appState.rcloneAvailable ? "Re-download & Install Bundled" : "Download & Install Bundled") {
                                        AppState.shared.downloadRclone()
                                    }
                                    .buttonStyle(.bordered)
                                    .padding(.top, 4)
                                }

                                if let error = appState.downloadError {
                                    Text(error)
                                        .font(.caption)
                                        .foregroundColor(.red)
                                        .lineLimit(3)
                                        .padding(.top, 2)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                    }

                    GroupBox(label: Text("Mount Options").font(.headline)) {
                        VStack(spacing: 12) {
                            HStack {
                                Text("Mount Location:")
                                Spacer()
                                Picker("", selection: Binding(
                                    get: { appState.mountPoint },
                                    set: { val in
                                        if val == "choose" {
                                            chooseMountLocation()
                                        } else {
                                            appState.mountPoint = val
                                        }
                                    }
                                )) {
                                    Text(appState.mountPoint).tag(appState.mountPoint)
                                    Text("Choose…").tag("choose")
                                }
                                .pickerStyle(.menu)
                                .frame(width: 250)
                            }

                            HStack {
                                Text("Refresh Interval:")
                                Spacer()
                                Picker("", selection: $appState.refreshInterval) {
                                    Text("2 seconds").tag(TimeInterval(2))
                                    Text("5 seconds").tag(TimeInterval(5))
                                    Text("10 seconds").tag(TimeInterval(10))
                                    Text("30 seconds").tag(TimeInterval(30))
                                    Text("1 minute").tag(TimeInterval(60))
                                }
                                .pickerStyle(.menu)
                                .frame(width: 250)
                            }

                            Divider()

                            Toggle("Start at Login", isOn: $appState.startAtLogin)
                                .toggleStyle(.checkbox)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Close") {
                    NSApp.keyWindow?.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480, height: 420)
        .sheet(isPresented: $isShowingConnectSheet) {
            ConnectSheetView(isPresented: $isShowingConnectSheet)
        }
    }

    private func chooseMountLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose where Filen will be mounted"
        panel.prompt = "Select"
        panel.directoryURL = URL(fileURLWithPath: (appState.mountPoint as NSString).deletingLastPathComponent)

        if panel.runModal() == .OK, let url = panel.url {
            appState.mountPoint = url.path
        }
    }
}

// MARK: - Connect Sheet

struct ConnectSheetView: View {
    @Binding var isPresented: Bool
    @ObservedObject var appState = AppState.shared

    @State private var email = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var isConnecting = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Connect to Filen")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Email")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    TextField("", text: $email)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Password")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    SecureField("", text: $password)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("API Key")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack(spacing: 6) {
                        TextField("", text: $apiKey)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))

                        Button(action: {
                            if let pasted = NSPasteboard.general.string(forType: .string) {
                                apiKey = pasted
                            }
                        }) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 13))
                        }
                        .buttonStyle(.bordered)
                        .frame(width: 32, height: 24)
                        .help("Paste from clipboard")
                    }

                    Text("Obtained via Filen CLI `export-api-key` command.")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(.vertical, 8)

            if let error = appState.setupError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }

            if isConnecting {
                ProgressView()
                    .scaleEffect(0.8)
                    .padding(.vertical, 4)
            } else {
                HStack(spacing: 12) {
                    Button("Cancel") {
                        appState.setupError = nil
                        isPresented = false
                    }
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button("Connect") {
                        isConnecting = true
                        appState.setupError = nil

                        let e = email, p = password, k = apiKey
                        DispatchQueue.global(qos: .userInitiated).async {
                            appState.setupAccount(email: e, password: p, apiKey: k)

                            DispatchQueue.main.async {
                                isConnecting = false
                                if appState.isConfigured {
                                    isPresented = false
                                }
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(email.isEmpty || password.isEmpty || apiKey.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
