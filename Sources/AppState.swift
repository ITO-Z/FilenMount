import Foundation
import Combine
import AppKit

class AppState: ObservableObject {
    static let shared = AppState()
    
    // MARK: - Published Properties Synced with UserDefaults/Keychain
    
    @Published var mountPoint: String {
        didSet {
            UserDefaults.standard.set(mountPoint, forKey: "mountPoint")
            log("Mount location changed to \(mountPoint)")
        }
    }
    
    @Published var refreshInterval: TimeInterval {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "refreshInterval")
            log("Refresh interval changed to \(refreshInterval)s")
            startAutoRefresh()
        }
    }
    
    @Published var accountEmail: String {
        didSet {
            UserDefaults.standard.set(accountEmail, forKey: "accountEmail")
        }
    }
    
    @Published var startAtLogin: Bool {
        didSet {
            if startAtLogin != isLoginItemEnabled() {
                toggleLoginItem()
            }
        }
    }
    
    // MARK: - Dynamic Status Properties
    
    @Published var isMounted = false
    @Published var storageInfo = "Loading…"
    @Published var isConfigured = false
    @Published var rcloneAvailable = false
    @Published var rcloneVersion = "None"
    @Published var rcloneIsManaged = false
    @Published var isDownloadingRclone = false
    @Published var downloadProgress: Double = 0.0
    @Published var setupError: String? = nil
    @Published var downloadError: String? = nil
    
    // MARK: - Private Members
    
    private var mountProcess: Process?
    private var refreshTimer: Timer?
    private var cancelables = Set<AnyCancellable>()
    private var storageBackoff: TimeInterval = 0
    private static let storageBaseInterval: TimeInterval = 10
    
    private init() {
        // Load settings from UserDefaults
        let defaultMountPoint = (NSHomeDirectory() as NSString).appendingPathComponent("filen")
        self.mountPoint = UserDefaults.standard.string(forKey: "mountPoint") ?? defaultMountPoint
        
        let interval = UserDefaults.standard.double(forKey: "refreshInterval")
        self.refreshInterval = interval > 0 ? interval : 10.0
        
        self.accountEmail = UserDefaults.standard.string(forKey: "accountEmail") ?? ""
        
        // Start login is initialized to false, then synced
        self.startAtLogin = false
        self.startAtLogin = isLoginItemEnabled()
        
        // Check rclone availability and version synchronously at init
        self.rcloneVersion = RcloneManager.shared.getVersion()
        self.rcloneIsManaged = RcloneManager.shared.isManaged
        self.rcloneAvailable = RcloneManager.shared.rcloneAvailable
        
        // Check if filen remote is configured in rclone
        self.isConfigured = RcloneManager.shared.isFilenConfigured()
        
        // If configured but no email saved (pre-existing rclone config), read it from config
        if self.accountEmail.isEmpty && self.isConfigured {
            if let email = RcloneManager.shared.getFilenEmail() {
                self.accountEmail = email
            }
        }
        
        // Periodically refresh mount status and storage info
        startAutoRefresh()
        refreshAll()
    }
    
    func updateRcloneStatus() {
        self.rcloneVersion = RcloneManager.shared.getVersion()
        self.rcloneIsManaged = RcloneManager.shared.isManaged
        self.rcloneAvailable = RcloneManager.shared.rcloneAvailable
    }
    
    // MARK: - Managed Rclone Download
    
    func downloadRclone() {
        guard !isDownloadingRclone else { return }
        
        isDownloadingRclone = true
        downloadProgress = 0.0
        downloadError = nil
        
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            DispatchQueue.main.async {
                let current = self.downloadProgress
                if current < 0.95 {
                    self.downloadProgress = min(0.95, current + 0.015)
                } else {
                    timer.invalidate()
                }
            }
        }
        
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let _ = try await RcloneManager.shared.downloadRclone { _ in }
                
                DispatchQueue.main.async {
                    self.downloadProgress = 1.0
                    self.isDownloadingRclone = false
                    self.updateRcloneStatus()
                    self.isConfigured = RcloneManager.shared.isFilenConfigured()
                }
            } catch {
                log("Failed to download rclone: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.isDownloadingRclone = false
                    self.downloadError = error.localizedDescription
                    self.updateRcloneStatus()
                }
            }
        }
    }
    
    // MARK: - Account Setup & Disconnect
    
    func setupAccount(email: String, password: String, apiKey: String) {
        do {
            try RcloneManager.shared.configureFilenRemote(email: email, password: password, apiKey: apiKey)
            
            KeychainHelper.save(key: "filenPassword", value: password)
            KeychainHelper.save(key: "filenApiKey", value: apiKey)
            
            DispatchQueue.main.async {
                self.setupError = nil
                self.accountEmail = email
                self.isConfigured = true
                self.refreshAll()
                if !self.isMounted {
                    self.mount()
                }
            }
        } catch {
            log("Account setup failed: \(error.localizedDescription)")
            DispatchQueue.main.async {
                self.setupError = error.localizedDescription
            }
        }
    }
    
    func disconnectAccount() {
        log("Disconnecting account...")
        
        // Update UI state immediately so the view refreshes
        self.isConfigured = false
        self.accountEmail = ""
        self.storageInfo = "Not connected"
        
        DispatchQueue.global(qos: .userInitiated).async {
            if self.isMounted {
                self.unmount()
            }
            
            // Delete rclone configuration
            try? RcloneManager.shared.deleteFilenRemote()
            
            // Remove credentials from Keychain
            KeychainHelper.delete(key: "filenPassword")
            KeychainHelper.delete(key: "filenApiKey")
            
            log("Account disconnected successfully.")
        }
    }
    
    // MARK: - Mount & Unmount Operations
    
    func toggleMount() {
        if isMounted {
            unmount()
        } else {
            mount()
        }
    }
    
    func mount() {
        guard !isMounted else { return }
        let rPath = RcloneManager.shared.rclonePath
        guard !rPath.isEmpty else {
            log("Mount failed: rclone binary not found.")
            return
        }
        
        log("Mounting \(mountPoint)…")
        
        killRcloneProcesses()
        Thread.sleep(forTimeInterval: 0.3)
        
        let fm = FileManager.default
        if !fm.fileExists(atPath: mountPoint) {
            do {
                try fm.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
            } catch {
                log("Failed to create mount point directory: \(error)")
                return
            }
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rPath)
        let configPath = RcloneManager.shared.configFileURL.path
        process.arguments = ["--config", configPath, "mount", "filen:", mountPoint, "--dir-cache-time", "2s", "--vfs-cache-mode", "full", "--allow-non-empty"]
        process.standardOutput = FileHandle.nullDevice
        
        let mountErrPipe = Pipe()
        process.standardError = mountErrPipe
        
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            if status != 0 {
                let errData = mountErrPipe.fileHandleForReading.readDataToEndOfFile()
                if let errStr = String(data: errData, encoding: .utf8), !errStr.isEmpty {
                    log("rclone mount error: \(errStr)")
                }
            }
            log("rclone exited with status \(status)")
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isMounted {
                    self.isMounted = false
                }
            }
        }
        
        do {
            try process.run()
            mountProcess = process
            log("rclone started (PID \(process.processIdentifier))")
            
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self = self else { return }
                if self.mountProcess?.isRunning == true {
                    self.isMounted = true
                    log("Mounted successfully")
                } else {
                    self.isMounted = false
                    log("Mount failed")
                }
            }
        } catch {
            log("Failed to start rclone mount process: \(error)")
        }
    }
    
    func unmount() {
        log("Unmounting…")
        isMounted = false
        mountProcess = nil
        
        let umount = Process()
        umount.executableURL = URL(fileURLWithPath: "/sbin/umount")
        umount.arguments = [mountPoint]
        umount.standardOutput = FileHandle.nullDevice
        umount.standardError = FileHandle.nullDevice
        do {
            try umount.run()
            umount.waitUntilExit()
            if umount.terminationStatus != 0 {
                log("Normal umount failed, trying force umount")
                let force = Process()
                force.executableURL = URL(fileURLWithPath: "/sbin/umount")
                force.arguments = ["-f", mountPoint]
                force.standardOutput = FileHandle.nullDevice
                force.standardError = FileHandle.nullDevice
                try? force.run()
                force.waitUntilExit()
            }
        } catch {
            log("umount execution error: \(error)")
        }
        
        killRcloneProcesses()
        Thread.sleep(forTimeInterval: 0.3)
        log("Unmounted successfully")
    }
    
    func killRcloneProcesses() {
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/bin/sh")
        kill.arguments = ["-c", "pkill -f 'rclone.*mount filen:'"]
        kill.standardOutput = FileHandle.nullDevice
        kill.standardError = FileHandle.nullDevice
        try? kill.run()
        kill.waitUntilExit()
    }
    
    func detectExistingMount() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "pgrep -f 'rclone.*mount filen:'"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mounted = !output.isEmpty && process.terminationStatus == 0
            DispatchQueue.main.async {
                self.isMounted = mounted
            }
        } catch {
            DispatchQueue.main.async {
                self.isMounted = false
            }
        }
    }
    
    // MARK: - Refresh Storage Info
    
    func refreshAll() {
        detectExistingMount()
        refreshStorageInfo()
    }
    
    func refreshStorageInfo() {
        let rPath = RcloneManager.shared.rclonePath
        guard !rPath.isEmpty, isConfigured else {
            DispatchQueue.main.async {
                self.storageInfo = self.isConfigured ? "Loading…" : "Not connected"
            }
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            
            let configPath = RcloneManager.shared.configFileURL.path
            let process = Process()
            process.executableURL = URL(fileURLWithPath: rPath)
            process.arguments = ["--config", configPath, "about", "filen:", "--json"]
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            
            do {
                try process.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                
                let finished = DispatchGroup()
                finished.enter()
                DispatchQueue.global().async {
                    process.waitUntilExit()
                    finished.leave()
                }
                _ = finished.wait(timeout: .now() + 10)
                
                if process.isRunning {
                    process.terminate()
                    log("rclone about timed out")
                }
                
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                if !errStr.isEmpty {
                    log("rclone about stderr: \(errStr)")
                }
                
                let errorMsg = self.extractRcloneError(errStr)
                
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let total = json["total"] as? Int64,
                   let used = json["used"] as? Int64 {
                    
                    let info = "\(fmtBytes(used)) / \(fmtBytes(total))"
                    DispatchQueue.main.async {
                        self.storageBackoff = 0
                        self.storageInfo = info
                    }
                } else if !errorMsg.isEmpty {
                    self.storageBackoff = min(self.storageBackoff * 2 + 5, 120)
                    log("Storage info unavailable, backing off \(Int(self.storageBackoff))s")
                    DispatchQueue.main.async {
                        self.storageInfo = errorMsg
                    }
                } else {
                    self.storageBackoff = min(self.storageBackoff * 2 + 5, 120)
                    log("Storage info unavailable, backing off \(Int(self.storageBackoff))s")
                    self.refreshStorageInfoFallback()
                }
            } catch {
                self.storageBackoff = min(self.storageBackoff * 2 + 5, 120)
                log("Storage info unavailable, backing off \(Int(self.storageBackoff))s")
                DispatchQueue.main.async {
                    self.storageInfo = "Storage unavailable"
                }
            }
        }
    }
    
    private func refreshStorageInfoFallback() {
        let rPath = RcloneManager.shared.rclonePath
        guard !rPath.isEmpty else { return }
        
        let configPath = RcloneManager.shared.configFileURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rPath)
        process.arguments = ["--config", configPath, "about", "filen:"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            
            let finished = DispatchGroup()
            finished.enter()
            DispatchQueue.global().async {
                process.waitUntilExit()
                finished.leave()
            }
            _ = finished.wait(timeout: .now() + 10)
            
            if process.isRunning { process.terminate() }
            
            let output = String(data: data, encoding: .utf8) ?? ""
            let info = self.parseAboutOutput(output)
            DispatchQueue.main.async {
                self.storageInfo = info
            }
        } catch {
            DispatchQueue.main.async {
                self.storageInfo = "Storage unavailable"
            }
        }
    }
    
    private func parseAboutOutput(_ output: String) -> String {
        var t = "", u = ""
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Total:") { t = extractSize(trimmed) }
            else if trimmed.hasPrefix("Used:") { u = extractSize(trimmed) }
        }
        return (!t.isEmpty && !u.isEmpty) ? "\(u) / \(t)" : "Storage unavailable"
    }
    
    private func extractSize(_ line: String) -> String {
        let parts = line.components(separatedBy: ":")
        guard parts.count >= 2 else { return line }
        return parts[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces)
    }
    
    private func extractRcloneError(_ stderr: String) -> String {
        for line in stderr.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("CRITICAL:") {
                if let range = trimmed.range(of: "CRITICAL:") {
                    return String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return "Storage unavailable"
    }
    
    func startAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.storageBaseInterval, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.storageBackoff > 0 {
                log("Skipping storage refresh (backoff \(Int(self.storageBackoff))s)")
                self.storageBackoff = max(0, self.storageBackoff - Self.storageBaseInterval)
                return
            }
            self.refreshAll()
        }
    }
    
    // MARK: - Login Item Management
    
    private func isLoginItemEnabled() -> Bool {
        let fm = FileManager.default
        let plistPath = (fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path as NSString).appendingPathComponent(launchAgentPlistName)
        return fm.fileExists(atPath: plistPath)
    }
    
    private func toggleLoginItem() {
        if isLoginItemEnabled() {
            removeLoginItem()
        } else {
            addLoginItem()
        }
    }
    
    private func addLoginItem() {
        let fm = FileManager.default
        let launchAgentsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path
        let plistPath = (launchAgentsDir as NSString).appendingPathComponent(launchAgentPlistName)
        
        var execPath = CommandLine.arguments[0]
        if Bundle.main.bundlePath != CommandLine.arguments[0] {
            let bundleExec = (Bundle.main.bundlePath as NSString).appendingPathComponent("Contents/MacOS/FilenMount")
            if fm.fileExists(atPath: bundleExec) { execPath = bundleExec }
        }
        
        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "StandardOutPath": (logDir as NSString).appendingPathComponent("FilenMount.stdout.log"),
            "StandardErrorPath": (logDir as NSString).appendingPathComponent("FilenMount.stderr.log"),
        ]
        
        do {
            try fm.createDirectory(atPath: launchAgentsDir, withIntermediateDirectories: true)
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: URL(fileURLWithPath: plistPath))
            log("Login item added")
        } catch {
            log("Failed to add login item: \(error)")
        }
    }
    
    private func removeLoginItem() {
        let fm = FileManager.default
        let plistPath = (fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path as NSString).appendingPathComponent(launchAgentPlistName)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["unload", plistPath]
        try? process.run()
        process.waitUntilExit()
        try? fm.removeItem(atPath: plistPath)
        log("Login item removed")
    }
    
    func openInFinder() {
        guard isMounted else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: mountPoint)
    }
    
    func uninstallRclone() {
        do {
            try RcloneManager.shared.uninstallManagedRclone()
            DispatchQueue.main.async {
                self.updateRcloneStatus()
                self.downloadError = nil
            }
        } catch {
            log("Failed to uninstall rclone: \(error.localizedDescription)")
            DispatchQueue.main.async {
                self.downloadError = error.localizedDescription
            }
        }
    }
    
    func openRcloneLocation() {
        RcloneManager.shared.openRcloneLocation()
    }
}
