import AppKit
import Foundation

// MARK: - Constants

let launchAgentLabel = "com.filenmount.app"
let launchAgentPlistName = "\(launchAgentLabel).plist"

let logDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs")
let logFile = (logDir as NSString).appendingPathComponent("FilenMount.log")

let defaults = UserDefaults.standard

var savedMountPoint: String {
    get { defaults.string(forKey: "mountPoint") ?? (NSHomeDirectory() as NSString).appendingPathComponent("filen") }
    set { defaults.set(newValue, forKey: "mountPoint") }
}

var savedRemote: String {
    get { defaults.string(forKey: "remote") ?? "filen:" }
    set { defaults.set(newValue, forKey: "remote") }
}

var savedRefreshInterval: TimeInterval {
    get { let v = defaults.double(forKey: "refreshInterval"); return v > 0 ? v : 2.0 }
    set { defaults.set(newValue, forKey: "refreshInterval") }
}

// MARK: - Logging

func log(_ message: String) {
    let timestamp = ISO8601DateFormatter().string(from: Date())
    let line = "[\(timestamp)] \(message)\n"
    let url = URL(fileURLWithPath: logFile)
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: logFile) {
            if let fh = try? FileHandle(forWritingTo: url) {
                fh.seekToEndOfFile()
                fh.write(data)
                fh.closeFile()
            }
        } else {
            try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
            try? data.write(to: url)
        }
    }
    print(message)
}

// MARK: - Helpers

func findRclone() -> String {
    let candidates = [
        "\(NSHomeDirectory())/.local/bin/rclone",
        "/opt/homebrew/bin/rclone",
        "/usr/local/bin/rclone",
        "/Users/victor/rclone-v1.73.5-osx-amd64/rclone",
    ]
    for path in candidates {
        if FileManager.default.isExecutableFile(atPath: path) { return path }
    }
    return ""
}

let rclonePath = findRclone()

func isAlreadyRunning() -> Bool {
    let myPID = ProcessInfo.processInfo.processIdentifier
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "pgrep -x FilenMount"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try? process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if output.isEmpty { return false }
    let pids = output.components(separatedBy: "\n").compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
    for pid in pids {
        if pid != myPID && pid > 0 { return true }
    }
    return false
}

func fmtBytes(_ bytes: Int64) -> String {
    let b = Double(bytes)
    if b >= 1_073_741_824 * 1024 { return String(format: "%.2f TiB", b / (1_073_741_824 * 1024)) }
    if b >= 1_073_741_824 { return String(format: "%.2f GiB", b / 1_073_741_824) }
    if b >= 1_048_576 { return String(format: "%.3f MiB", b / 1_048_576) }
    if b >= 1024 { return String(format: "%.1f KiB", b / 1024) }
    return "\(bytes) B"
}

let knownFolders: [(String, String)] = [
    ("Home", NSHomeDirectory()),
    ("Desktop", (NSHomeDirectory() as NSString).appendingPathComponent("Desktop")),
    ("Documents", (NSHomeDirectory() as NSString).appendingPathComponent("Documents")),
    ("Downloads", (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")),
]

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var menu: NSMenu!
    var refreshTimer: Timer?

    var mountProcess: Process?
    var isMounted = false
    var storageInfo: String = "Loading…"

    var storageMenuItem: NSMenuItem!
    var mountMenuItem: NSMenuItem!
    var statusMenuItem: NSMenuItem!
    var mountLocationItem: NSMenuItem!
    var refreshIntervalItem: NSMenuItem!
    var loginMenuItem: NSMenuItem!

    var mountPointPath: String { savedMountPoint }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("FilenMount starting. rclone: \(rclonePath)")
        log("Mount point: \(mountPointPath)")

        // Catch SIGTERM/SIGINT to unmount before exit
        signal(SIGTERM) { _ in performSignalUnmount() }
        signal(SIGINT) { _ in performSignalUnmount() }
        atexit {
            performSignalUnmount()
        }

        setupStatusItem()
        detectExistingMount()
        refreshAll()
        startAutoRefresh()

        if !isMounted {
            mount()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        performSignalUnmount()
    }

    // MARK: - Status Bar

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let iconURL = Bundle.main.url(forResource: "menubar-icon", withExtension: "pdf"),
               let image = NSImage(contentsOf: iconURL) {
                image.isTemplate = true
                image.size = NSSize(width: 18, height: 18)
                button.image = image
            } else {
                let image = NSImage(systemSymbolName: "internaldrive", accessibilityDescription: "FilenMount")
                image?.isTemplate = true
                button.image = image
            }
        }
        buildMenu()
        statusItem.menu = menu
    }

    func buildMenu() {
        menu = NSMenu()
        menu.autoenablesItems = false

        // Storage
        storageMenuItem = NSMenuItem(title: storageInfo, action: nil, keyEquivalent: "")
        storageMenuItem.isEnabled = false
        menu.addItem(storageMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Status + Mount/Unmount
        statusMenuItem = NSMenuItem(title: isMounted ? "● Mounted" : "○ Not mounted", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        mountMenuItem = NSMenuItem(title: isMounted ? "Unmount" : "Mount", action: #selector(toggleMount), keyEquivalent: "m")
        mountMenuItem.target = self
        menu.addItem(mountMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Remote submenu
        let remoteMenu = NSMenu()
        let currentRemote = savedRemote
        let remotes = listRcloneRemotes()
        for remote in remotes {
            let item = NSMenuItem(title: remote, action: #selector(setRemote(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = remote
            item.state = remote == currentRemote ? .on : .off
            remoteMenu.addItem(item)
        }
        if remotes.isEmpty {
            let item = NSMenuItem(title: "No remotes found", action: nil, keyEquivalent: "")
            item.isEnabled = false
            remoteMenu.addItem(item)
        }

        let remoteItem = NSMenuItem(title: "Remote", action: nil, keyEquivalent: "")
        remoteItem.submenu = remoteMenu
        menu.addItem(remoteItem)

        // Mount Location submenu
        let mountLocMenu = NSMenu()
        let currentPath = savedMountPoint
        for (name, path) in knownFolders {
            let item = NSMenuItem(title: name, action: #selector(setMountLocation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = path
            item.state = path == currentPath ? .on : .off
            mountLocMenu.addItem(item)
        }
        let isCustom = knownFolders.allSatisfy { $0.1 != currentPath }
        if isCustom {
            let item = NSMenuItem(title: (currentPath as NSString).lastPathComponent, action: #selector(setMountLocation(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = currentPath
            item.state = .on
            mountLocMenu.insertItem(item, at: 0)
        }
        mountLocMenu.addItem(NSMenuItem.separator())
        let chooseItem = NSMenuItem(title: "Choose…", action: #selector(chooseMountLocation), keyEquivalent: "")
        chooseItem.target = self
        mountLocMenu.addItem(chooseItem)

        mountLocationItem = NSMenuItem(title: "Mount Location", action: nil, keyEquivalent: "")
        mountLocationItem.submenu = mountLocMenu
        menu.addItem(mountLocationItem)

        // Refresh Interval submenu
        let refreshMenu = NSMenu()
        let intervals: [(String, TimeInterval)] = [
            ("2s", 2), ("5s", 5), ("10s", 10), ("30s", 30), ("60s", 60),
        ]
        for (label, val) in intervals {
            let item = NSMenuItem(title: label, action: #selector(setRefreshInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(val)
            item.state = val == savedRefreshInterval ? .on : .off
            refreshMenu.addItem(item)
        }

        refreshIntervalItem = NSMenuItem(title: "Refresh Interval", action: nil, keyEquivalent: "")
        refreshIntervalItem.submenu = refreshMenu
        menu.addItem(refreshIntervalItem)

        // Start at Login
        loginMenuItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "l")
        loginMenuItem.target = self
        loginMenuItem.state = isLoginItemEnabled() ? .on : .off
        menu.addItem(loginMenuItem)

        menu.addItem(NSMenuItem.separator())

        // Quit
        let quitItem = NSMenuItem(title: "Quit FilenMount", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func rebuildMenu() {
        buildMenu()
        statusItem.menu = menu
    }

    // MARK: - Remote

    func listRcloneRemotes() -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rclonePath)
        process.arguments = ["listremotes"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            return output.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } catch {
            log("Failed to list remotes: \(error)")
            return []
        }
    }

    @objc func setRemote(_ sender: NSMenuItem) {
        guard let remote = sender.representedObject as? String else { return }
        savedRemote = remote
        log("Remote changed to \(remote)")
        rebuildMenu()
        refreshAll()
    }

    // MARK: - Mount Location

    @objc func setMountLocation(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        savedMountPoint = path
        log("Mount location changed to \(path)")
        rebuildMenu()
    }

    @objc func chooseMountLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose where Filen will be mounted"
        panel.prompt = "Select"
        panel.directoryURL = URL(fileURLWithPath: (savedMountPoint as NSString).deletingLastPathComponent)

        if panel.runModal() == .OK, let url = panel.url {
            savedMountPoint = url.path
            log("Mount location changed to \(url.path)")
            rebuildMenu()
        }
    }

    // MARK: - Refresh Interval

    @objc func setRefreshInterval(_ sender: NSMenuItem) {
        savedRefreshInterval = TimeInterval(sender.tag)
        log("Refresh interval changed to \(sender.tag)s")
        startAutoRefresh()
        rebuildMenu()
    }

    // MARK: - Login Item

    func isLoginItemEnabled() -> Bool {
        let fm = FileManager.default
        let plistPath = (fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path as NSString).appendingPathComponent(launchAgentPlistName)
        return fm.fileExists(atPath: plistPath)
    }

    @objc func toggleLoginItem() {
        if isLoginItemEnabled() { removeLoginItem() } else { addLoginItem() }
        rebuildMenu()
    }

    func addLoginItem() {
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

    func removeLoginItem() {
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

    // MARK: - Mount / Unmount

    @objc func toggleMount() {
        if isMounted { unmount() } else { mount() }
    }

    func mount() {
        guard !isMounted else { return }
        log("Mounting \(mountPointPath)…")

        killRcloneProcesses()
        Thread.sleep(forTimeInterval: 0.3)

        let fm = FileManager.default
        if !fm.fileExists(atPath: mountPointPath) {
            do {
                try fm.createDirectory(atPath: mountPointPath, withIntermediateDirectories: true)
            } catch {
                log("Failed to create mount point: \(error)")
                return
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: rclonePath)
        process.arguments = ["mount", savedRemote, mountPointPath, "--dir-cache-time", "2s", "--vfs-cache-mode", "full", "--allow-non-empty"]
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
                    self.rebuildMenu()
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
                    log("Mounted OK")
                } else {
                    self.isMounted = false
                    log("Mount failed")
                }
                self.rebuildMenu()
            }
        } catch {
            log("Failed to start rclone: \(error)")
        }
    }

    func killRcloneProcesses() {
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/bin/sh")
        kill.arguments = ["-c", "pkill -f 'rclone mount \(savedRemote)'"]
        kill.standardOutput = FileHandle.nullDevice
        kill.standardError = FileHandle.nullDevice
        try? kill.run()
        kill.waitUntilExit()
    }

    func waitForProcessExit(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    func unmount() {
        log("Unmounting…")
        isMounted = false
        mountProcess = nil

        let umount = Process()
        umount.executableURL = URL(fileURLWithPath: "/sbin/umount")
        umount.arguments = [mountPointPath]
        umount.standardOutput = FileHandle.nullDevice
        umount.standardError = FileHandle.nullDevice
        do {
            try umount.run()
            umount.waitUntilExit()
            if umount.terminationStatus != 0 {
                log("Normal umount failed, trying force")
                let force = Process()
                force.executableURL = URL(fileURLWithPath: "/sbin/umount")
                force.arguments = ["-f", mountPointPath]
                force.standardOutput = FileHandle.nullDevice
                force.standardError = FileHandle.nullDevice
                try? force.run()
                force.waitUntilExit()
            }
        } catch {
            log("umount error: \(error)")
        }

        killRcloneProcesses()
        Thread.sleep(forTimeInterval: 0.3)

        log("Unmounted")
        rebuildMenu()
    }

    func detectExistingMount() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "pgrep -f 'rclone mount \(savedRemote)'"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            isMounted = !output.isEmpty && process.terminationStatus == 0
        } catch {
            isMounted = false
        }
        rebuildMenu()
    }

    // MARK: - Refresh

    func refreshAll() {
        refreshStorageInfo()
        detectExistingMount()
    }

    func refreshStorageInfo() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: rclonePath)
            process.arguments = ["about", savedRemote, "--json"]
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

                if let errStr = String(data: errData, encoding: .utf8), !errStr.isEmpty {
                    log("rclone about stderr: \(errStr)")
                }

                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let total = json["total"] as? Int64,
                   let used = json["used"] as? Int64 {

                    let info = "\(fmtBytes(used)) / \(fmtBytes(total))"
                    self.storageInfo = info
                    DispatchQueue.main.async {
                        self.storageMenuItem.title = info
                    }
                } else {
                    self.refreshStorageInfoFallback()
                }
            } catch {
                DispatchQueue.main.async {
                    self.storageInfo = "Storage unavailable"
                    self.storageMenuItem.title = self.storageInfo
                }
            }
        }
    }

    func refreshStorageInfoFallback() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rclonePath)
        process.arguments = ["about", savedRemote]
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
                self.storageMenuItem.title = info
            }
        } catch {
            DispatchQueue.main.async {
                self.storageInfo = "Storage unavailable"
                self.storageMenuItem.title = self.storageInfo
            }
        }
    }

    func parseAboutOutput(_ output: String) -> String {
        var t = "", u = ""
        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Total:") { t = extractSize(trimmed) }
            else if trimmed.hasPrefix("Used:") { u = extractSize(trimmed) }
        }
        return (!t.isEmpty && !u.isEmpty) ? "\(u) / \(t)" : "Storage unavailable"
    }

    func extractSize(_ line: String) -> String {
        let parts = line.components(separatedBy: ":")
        guard parts.count >= 2 else { return line }
        return parts[1...].joined(separator: ":").trimmingCharacters(in: .whitespaces)
    }

    func startAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: savedRefreshInterval, repeats: true) { [weak self] _ in
            self?.refreshAll()
        }
    }

    // MARK: - Quit

    @objc func quitApp() {
        refreshTimer?.invalidate()
        performSignalUnmount()
        NSApplication.shared.terminate(nil)
    }
}

var _signalUnmountDone = false

func performSignalUnmount() {
    guard !_signalUnmountDone else { return }
    _signalUnmountDone = true

    let mountPath = savedMountPoint

    let umount = Process()
    umount.executableURL = URL(fileURLWithPath: "/sbin/umount")
    umount.arguments = [mountPath]
    umount.standardOutput = FileHandle.nullDevice
    umount.standardError = FileHandle.nullDevice
    do {
        try umount.run()
        umount.waitUntilExit()
        if umount.terminationStatus != 0 {
            let force = Process()
            force.executableURL = URL(fileURLWithPath: "/sbin/umount")
            force.arguments = ["-f", mountPath]
            force.standardOutput = FileHandle.nullDevice
            force.standardError = FileHandle.nullDevice
            try? force.run()
            force.waitUntilExit()
        }
    } catch {}

    let kill = Process()
    kill.executableURL = URL(fileURLWithPath: "/bin/sh")
    kill.arguments = ["-c", "pkill -f 'rclone mount \(savedRemote)'"]
    kill.standardOutput = FileHandle.nullDevice
    kill.standardError = FileHandle.nullDevice
    try? kill.run()
    kill.waitUntilExit()

    log("Cleaned up on exit")
}

// MARK: - Main

if isAlreadyRunning() {
    log("Another instance is already running, exiting.")
    _exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
