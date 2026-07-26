import AppKit
import Foundation
import SwiftUI
import Combine

// MARK: - Constants

let launchAgentLabel = "com.filenmount.app"
let launchAgentPlistName = "\(launchAgentLabel).plist"

let logDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs")
let logFile = (logDir as NSString).appendingPathComponent("FilenMount.log")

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

// MARK: - App Delegate

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    static func main() {
        if isAlreadyRunning() {
            log("Another instance is already running, exiting.")
            _exit(0)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
    var statusItem: NSStatusItem!
    var menu: NSMenu!
    private var cancelables = Set<AnyCancellable>()
    var settingsWindow: NSWindow?
    var settingsHostingController: NSHostingController<SettingsView>?

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("FilenMount starting.")
        log("Mount point configured: \(AppState.shared.mountPoint)")

        // Catch SIGTERM/SIGINT to unmount before exit
        signal(SIGTERM) { _ in performSignalUnmount() }
        signal(SIGINT) { _ in performSignalUnmount() }
        atexit {
            performSignalUnmount()
        }

        setupStatusItem()
        
        // Observe AppState to rebuild the menu automatically when any properties change
        AppState.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancelables)

        // First run check - if rclone isn't found or not configured, open settings.
        // Otherwise, auto-mount if it was configured.
        if !AppState.shared.rcloneAvailable || !AppState.shared.isConfigured {
            openSettings()
        } else if !AppState.shared.isMounted {
            AppState.shared.mount()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        
        let state = AppState.shared
        
        // 1. Account Email
        if state.isConfigured {
            let emailItem = NSMenuItem(title: state.accountEmail, action: nil, keyEquivalent: "")
            emailItem.isEnabled = false
            menu.addItem(emailItem)
            
            // 2. Storage Usage Info
            let storageItem = NSMenuItem(title: state.storageInfo, action: nil, keyEquivalent: "")
            storageItem.isEnabled = false
            menu.addItem(storageItem)
            
            menu.addItem(NSMenuItem.separator())
        }

        // 3. Status + Mount/Unmount
        let statusItem = NSMenuItem(title: state.isMounted ? "● Mounted" : "○ Not mounted", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        let mountMenuItem = NSMenuItem(
            title: state.isMounted ? "Unmount" : "Mount",
            action: #selector(toggleMount),
            keyEquivalent: "m"
        )
        mountMenuItem.target = self
        mountMenuItem.isEnabled = state.isConfigured
        menu.addItem(mountMenuItem)
        
        // 4. Open in Finder
        let finderItem = NSMenuItem(
            title: "Open in Finder",
            action: #selector(openInFinder),
            keyEquivalent: "f"
        )
        finderItem.target = self
        finderItem.isEnabled = state.isMounted
        menu.addItem(finderItem)

        menu.addItem(NSMenuItem.separator())

        // 5. Settings...
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        // 6. Quit
        let quitItem = NSMenuItem(title: "Quit FilenMount", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    func rebuildMenu() {
        buildMenu()
        statusItem.menu = menu
    }

    // MARK: - Actions

    @objc func toggleMount() {
        AppState.shared.toggleMount()
    }

    @objc func openInFinder() {
        AppState.shared.openInFinder()
    }

    @objc func openSettings() {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(self)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.title = "FilenMount Settings"
        window.isReleasedWhenClosed = false
        
        let hostingController = NSHostingController(rootView: SettingsView())
        window.contentViewController = hostingController
        
        self.settingsWindow = window
        self.settingsHostingController = hostingController
        window.makeKeyAndOrderFront(self)
        NSApp.activate(ignoringOtherApps: true)
        
        // Clear window reference when closed to prevent leak
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: nil
        ) { [weak self] _ in
            self?.settingsWindow = nil
        }
    }

    @objc func quitApp() {
        performSignalUnmount()
        NSApplication.shared.terminate(nil)
    }
}

var _signalUnmountDone = false

func performSignalUnmount() {
    guard !_signalUnmountDone else { return }
    _signalUnmountDone = true
    AppState.shared.unmount()
    log("Cleaned up on exit")
}
